local M = {}
M.default_config = {
	code_paths = {},
	paths_file = vim.fn.stdpath("data") .. "/headers.nvim/paths.lua",
	ignore_filetypes = {
		"sh",
		"zsh",
		"bash",
		"fish",
		"vim",
		"markdown",
		"txt",
		"json",
		"yaml",
		"toml",
		"ini",
		"html",
		"css",
		"sql",
		"xml",
		"cmake",
		"make",
		"diff",
		"patch",
		"git",
		"gitcommit",
		"gitrebase",
		"gitsendemail",
		"gitconfig",
		"gitignore",
		"gitattributes",
	},
}
local config_file_footer = [[

-- This footer gets readded when headers.nvim saves this file!
-- There is no need to reopen neovim after saving this file!
--
-- Lists are checked in this order: 1.file 2.folders, deepest first 3.root
--
-- to ignore warnings set to {} like this:
-- require("headers").example = {
--   ["/example/project/"] = {}
-- }
--
-- usage example:
-- require("headers").example = {
--   ["/example/project/"] = {
--     {
--       header = "",
--       footer = "// Licensed under the GPL3 or later versions of the GPL license.\n// See the LICENSE file in the project root for more information.",
--     },
--   }
-- }
--
-- Filetype specific warnings:
--
-- Entries with a filetype have priority,
-- an entry with no filetype matches everything else:
-- require("headers").example = {
--   ["/example/project/"] = {
--     { header = "// c and cpp", filetype = { "c", "cpp" } },
--     { header = "-- lua", filetype = "lua" },
--     { header = "# everything else" },
--   }
-- }
--
-- Filetype specific ignores:
-- require("headers").example = {
--   ["/example/project/"] = {
--     { header = "-- lua", filetype = "lua" }, -- warns on lua files
--     { filetype = "c" },                      -- ignore c files
--     {},                                      -- ignore everything not specified above
--   }
-- }
]]
M.roots = {}
M.files = {}
M.folders = {}
local header = ""
local footer = ""
---@type string?
local load_problem

--- Traverses folders from the deepest to the shallowest, executing the callback for each folder
---@param folder string
---@param callback fun(folder: string)
local function iterate_folders(folder, callback)
	if folder == nil then
		callback("/")
		return
	end

	callback(folder)
	local parent = folder:match("(.+)/")
	iterate_folders(parent, callback)
end

local function save()
	if load_problem ~= nil then
		return
	end

	vim.fn.mkdir(vim.fs.dirname(M.config.paths_file), "p")
	local file, err = io.open(M.config.paths_file, "w")
	local headers = [[require("headers")]]

	if file then
		file:write(
			headers
				.. ".files = "
				.. vim.inspect(M.files)
				.. "\n"
				.. headers
				.. ".folders = "
				.. vim.inspect(M.folders)
				.. "\n"
				.. headers
				.. ".roots = "
				.. vim.inspect(M.roots)
				.. "\n"
				.. config_file_footer
		)
		file:close()
	else
		error("Error opening file: " .. err)
	end
end

--- Executes a command and returns the output
---@param cmd string[]
---@param opts? vim.SystemOpts options passed to vim.system
---@return string? out command output, nil on error or non-zero exit code
local function system_out(cmd, opts)
	local ok, out = pcall(function()
		return vim.system(cmd, vim.tbl_extend("force", { text = true }, opts or {})):wait()
	end)

	if ok and out.code == 0 then
		return out.stdout or ""
	end

	return nil
end

--- Returns the most specific LSP root attached to the buffer that contains the file, nil if there's none.
---@param buf integer
---@param file string
---@return string? root
local function try_get_lsp_root(buf, file)
	if file == "" then
		return nil
	end

	local normalized_file = vim.fs.normalize(file):gsub("/+$", "")
	local roots = {}

	local function add_root(root)
		if root == nil or root == "" then
			return
		end

		root = vim.fs.normalize(root):gsub("/+$", "")

		if root == "" then
			root = "/"
		end

		if root == "/" or normalized_file == root or normalized_file:sub(1, #root + 1) == root .. "/" then
			table.insert(roots, root)
		end
	end

	for _, client in ipairs(vim.lsp.get_clients({ bufnr = buf })) do
		local config = client.config or {}

		for _, workspace in ipairs(client.workspace_folders or {}) do
			if workspace.uri ~= nil then
				add_root(vim.uri_to_fname(workspace.uri))
			else
				add_root(workspace.name)
			end
		end

		for _, workspace in ipairs(config.workspace_folders or {}) do
			if workspace.uri ~= nil then
				add_root(vim.uri_to_fname(workspace.uri))
			else
				add_root(workspace.name)
			end
		end

		add_root(client.root_dir or config.root_dir)
	end

	table.sort(roots, function(a, b)
		return #a > #b
	end)

	return roots[1]
end

--- Wraps paths still holding a lone entry in a list, an empty path stays empty
---@param paths table<string, table> normalized in place
local function migrate_to_list(paths)
	for path, value in pairs(paths) do
		if type(value) == "table" and value[1] == nil and next(value) ~= nil then
			paths[path] = { value }
		end
	end
end

local function load_paths()
	load_problem = nil
	M.files, M.folders, M.roots = {}, {}, {}

	if vim.uv.fs_stat(M.config.paths_file) == nil then
		return
	end

	local chunk, err = loadfile(M.config.paths_file)
	local ok = chunk ~= nil

	if ok then
		ok, err = pcall(chunk)
	end

	if not ok then
		load_problem = (tostring(err):gsub("^.-:(%d+): ", "line %1: ", 1))
		return
	end

	for _, kind in ipairs({ "files", "folders", "roots" }) do
		if type(M[kind]) ~= "table" then
			load_problem = 'require("headers").' .. kind .. " is a " .. type(M[kind]) .. ", expected a table"
			return
		end

		migrate_to_list(M[kind])
	end
end

--- Get the LSP or git root of the current buffer, loading the paths file
---@return string? root nil when there's none
local function get_root()
	local buf = vim.api.nvim_get_current_buf()
	local file = vim.api.nvim_buf_get_name(buf)
	local folder = vim.fs.dirname(file)

	load_paths()

	local root = try_get_lsp_root(buf, file)

	if root == nil and folder ~= nil and folder ~= "" then
		root = system_out({ "git", "rev-parse", "--show-toplevel" }, { cwd = folder })
	end

	if root ~= nil then
		root = vim.trim(root)
	end

	return root
end

--- Checks if a filetype field covers a filetype
---@param field string|string[] never nil
---@param filetype string
---@return boolean
local function has_filetype(field, filetype)
	if type(field) == "string" then
		return field == filetype
	end

	if type(field) ~= "table" then
		return false
	end

	return vim.tbl_contains(field, filetype)
end

--- Checks if an entry opts out, an entry only saying which filetypes it covers sets nothing
---@param entry table
---@return boolean
local function ignores(entry)
	for key in pairs(entry) do
		if key ~= "filetype" then
			return false
		end
	end

	return true
end

--- Returns the rules that apply for the buffer
---@param file string
---@param root string?
---@return { entries: table, path: string }[] rules
local function get_rules(file, root)
	local rules = {}

	if M.files[file] ~= nil then
		table.insert(rules, { entries = M.files[file], path = file })
	end

	iterate_folders(vim.fs.dirname(file), function(p)
		p = p:gsub("/+$", "") .. "/"

		if M.folders[p] ~= nil then
			table.insert(rules, { entries = M.folders[p], path = p })
		end
	end)

	if root ~= nil and M.roots[root] ~= nil then
		table.insert(rules, { entries = M.roots[root], path = root })
	end

	return rules
end

local entry_fields = { header = "string", footer = "string", filetype = "string" }

--- Checks entries against the format documented in the paths file
---@param entries table
---@return string? problem nil when the entries match it
local function validate(entries)
	if type(entries) ~= "table" then
		return "expected a list of entries, got a " .. type(entries)
	end

	if not vim.islist(entries) then
		return "expected a list of entries, got fields outside of a list"
	end

	for index, entry in ipairs(entries) do
		if type(entry) ~= "table" then
			return "entry " .. index .. " is a " .. type(entry) .. ", expected a table"
		end

		for key, value in pairs(entry) do
			if entry_fields[key] == nil then
				return "entry " .. index .. " has an unknown field '" .. tostring(key) .. "'"
			end

			if key == "filetype" and type(value) == "table" then
				if next(value) == nil then
					return "entry " .. index .. " has an empty filetype list, it would never match"
				end

				if not vim.islist(value) then
					return "entry " .. index .. " has a filetype table that is not a list"
				end

				for _, filetype in ipairs(value) do
					if type(filetype) ~= "string" then
						return "entry " .. index .. " lists a " .. type(filetype) .. " filetype, expected a string"
					end
				end
			elseif key == "filetype" and type(value) ~= "string" then
				return "entry " .. index .. " has a " .. type(value) .. " filetype, expected a string or a list of strings"
			elseif type(value) ~= entry_fields[key] then
				return "entry " .. index .. " has a " .. type(value) .. " " .. key .. ", expected a " .. entry_fields[key]
			end
		end
	end

	return nil
end

--- Formats the message shown for an invalid rule
---@param path string the path the rule is set under
---@param problem string
---@return string
local function invalid_config(path, problem)
	return "Invalid config for " .. path .. ": " .. problem .. ". Fix it with :HeadersConfig"
end

--- Returns the entry applying to the filetype, a filetype scoped entry takes priority
---@param entries table
---@param filetype string
---@return table? entry nil when no entry applies
local function pick_entry(entries, filetype)
	local catch_all

	for _, entry in ipairs(entries) do
		if entry.filetype == nil then
			if catch_all == nil then
				catch_all = entry
			end
		elseif has_filetype(entry.filetype, filetype) then
			return entry
		end
	end

	return catch_all
end

local function warn()
	local buf = vim.api.nvim_get_current_buf()
	local file = vim.api.nvim_buf_get_name(buf)

	if file == "" then
		return
	end

	local folder = vim.fs.dirname(file):gsub("/+$", "")
	if folder == "" then
		folder = "/"
	end

	local filetype = vim.api.nvim_get_option_value("filetype", { buf = buf })

	if
		not vim.tbl_isempty(M.config.code_paths)
		and not vim.tbl_contains(M.config.code_paths, function(p)
			p = vim.fs.normalize(p):gsub("/+$", "")
			if p == "" then
				p = "/"
			end

			return p == "/" or folder == p or folder:sub(1, #p + 1) == p .. "/"
		end, { predicate = true })
	then
		return
	end

	if
		not (vim.bo.modifiable and vim.bo.modified)
		or file == M.config.paths_file
		or ("/" .. vim.fs.normalize(file)):find("/%.git/") ~= nil
		or (folder ~= nil and folder ~= "" and system_out({ "git", "check-ignore", "-q", "--", file }, { cwd = folder }) ~= nil)
		or M.config.ignore_filetypes[filetype] == true
	then
		return
	end

	local root = get_root()

	if load_problem ~= nil then
		local namespace = vim.api.nvim_create_namespace("headers.nvim")
		header = ""
		footer = ""
		vim.diagnostic.set(namespace, buf, {
			{
				namespace = namespace,
				bufnr = buf,
				lnum = 0,
				col = 0,
				end_col = 999,
				severity = vim.diagnostic.severity.WARN,
				message = invalid_config(M.config.paths_file, load_problem),
			},
		})
		return
	end

	if root ~= nil and M.roots[root] == nil then
		M.roots[root] = { { header = "", footer = "" } }
		save()
		return
	end

	do
		local namespace = vim.api.nvim_create_namespace("headers.nvim")

		local rules = get_rules(file, root)

		if #rules == 0 then
			return
		end

		local entry, path

		for _, rule in ipairs(rules) do
			local problem = validate(rule.entries)

			if problem ~= nil then
				header = ""
				footer = ""
				vim.diagnostic.set(namespace, buf, {
					{
						namespace = namespace,
						bufnr = buf,
						lnum = 0,
						col = 0,
						end_col = 999,
						severity = vim.diagnostic.severity.WARN,
						message = invalid_config(rule.path, problem),
					},
				})
				return
			end

			-- an empty rule ignores everything
			if next(rule.entries) == nil then
				entry, path = {}, rule.path
				break
			end

			entry = pick_entry(rule.entries, filetype)

			if entry ~= nil then
				path = rule.path
				break
			end
		end

		if entry == nil then
			local entry_ft = filetype ~= "" and filetype or nil
			table.insert(rules[#rules].entries, { header = "", footer = "", filetype = entry_ft })
			save()
		end

		if entry == nil or ignores(entry) then
			header = ""
			footer = ""
			vim.diagnostic.reset(namespace, buf)
			return
		end

		header = entry.header or ""
		footer = entry.footer or ""

		if header == "" and footer == "" then
			vim.diagnostic.set(namespace, buf, {
				{
					namespace = namespace,
					bufnr = buf,
					lnum = 0,
					col = 0,
					end_col = 999,
					severity = vim.diagnostic.severity.WARN,
					message = "No header or footer set for this project at " .. path .. " Set it with :HeadersConfig",
				},
			})
			return
		end

		local diagnostics = {}

		if
			header ~= ""
			and header
				~= table.concat(vim.api.nvim_buf_get_lines(buf, 0, (1 + select(2, header:gsub("\n", "\n"))), false), "\n")
		then
			table.insert(diagnostics, {
				namespace = namespace,
				bufnr = buf,
				code = "missing-header",
				lnum = 0,
				col = 0,
				end_col = 999,
				severity = vim.diagnostic.severity.WARN,
				message = "File is lacking a header! \n'" .. header .. "'",
			})
		end

		local line_count = vim.api.nvim_buf_line_count(buf)
		local footer_start = math.max(line_count - (1 + select(2, footer:gsub("\n", "\n"))), 0)
		local footer_lnum = math.max(line_count - 1, 0)

		if
			footer ~= "" and footer ~= table.concat(vim.api.nvim_buf_get_lines(buf, footer_start, line_count, false), "\n")
		then
			table.insert(diagnostics, {
				namespace = namespace,
				bufnr = buf,
				code = "missing-footer",
				lnum = footer_lnum,
				col = 0,
				end_col = 999,
				severity = vim.diagnostic.severity.WARN,
				message = "File is lacking a footer! \n'" .. footer .. "'",
			})
		end

		vim.diagnostic.set(namespace, buf, diagnostics)
	end

	save()
end

--- Fixes hovered header/footer
function M.fix_hovered()
	local buf = vim.api.nvim_get_current_buf()
	local namespace = vim.api.nvim_create_namespace("headers.nvim")
	local warning_level = vim.diagnostic.severity.WARN
	local lnum = vim.api.nvim_win_get_cursor(0)[1] - 1
	local diagnostics = vim.diagnostic.get(buf, { namespace = namespace, lnum = lnum })

	for _, diagnostic in ipairs(diagnostics) do
		if diagnostic.severity == warning_level and diagnostic.code == "missing-header" and header ~= "" then
			vim.api.nvim_buf_set_lines(buf, 0, 0, false, vim.split(header, "\n"))
			return
		elseif diagnostic.severity == warning_level and diagnostic.code == "missing-footer" and footer ~= "" then
			vim.api.nvim_buf_set_lines(buf, -1, -1, false, vim.split(footer, "\n"))
			return
		end
	end
end

--- Asks how much to ignore, then sets the current buffer file, folder or root to ignore warnings
function M.ignore()
	local buf = vim.api.nvim_get_current_buf()
	local file = vim.api.nvim_buf_get_name(buf)
	local root = get_root()

	if file == "" then
		return
	end

	if load_problem ~= nil then
		vim.notify(invalid_config(M.config.paths_file, load_problem), vim.log.levels.WARN)
		return
	end

	local filetype = vim.api.nvim_get_option_value("filetype", { buf = buf })
	local folder = vim.fs.dirname(file):gsub("/+$", "") .. "/"

	local depths = { "file", "folder", root ~= nil and "root" or nil }

	vim.ui.select(depths, { prompt = "How much do you want to ignore?" }, function(depth)
		if depth == nil then
			return
		end

		-- when vim.ui.select is async, the paths file can reload M.files/M.folders/M.roots before the inner callback runs
		-- don't use outside bindings to those inside the inner callback
		local kind, path = "roots", root

		if depth == "file" then
			kind, path = "files", file
		elseif depth == "folder" then
			kind, path = "folders", folder
		end

		local function add(entry)
			-- an async vim.ui.select can reload a broken paths file
			if load_problem ~= nil then
				vim.notify(invalid_config(M.config.paths_file, load_problem), vim.log.levels.WARN)
				return
			end

			local rule = M[kind][path]
			local problem = rule ~= nil and validate(rule) or nil

			if problem ~= nil then
				vim.notify(invalid_config(path, problem), vim.log.levels.WARN)
				return
			end

			if rule ~= nil and next(rule) == nil then
				return
			end

			if rule == nil then
				rule = {}
				M[kind][path] = rule
			end

			table.insert(rule, 1, entry)
			save()

			if entry.filetype ~= nil or filetype == "" then
				return
			end

			-- a filetype entry has priority over the ignore, it was likely set on purpose so keep it
			for _, existing in ipairs(rule) do
				if existing.filetype ~= nil and has_filetype(existing.filetype, filetype) then
					if not ignores(existing) then
						vim.notify(
							"There is an existing warning for " .. filetype .. " filetypes, headers.nvim will not overwrite it!",
							vim.log.levels.WARN
						)
					end

					return
				end
			end
		end

		if depth == "file" or filetype == "" then
			add({})
			return
		end

		vim.ui.select({ "yes", "no" }, { prompt = "Want to ignore only " .. filetype .. " files?" }, function(only)
			if only == "yes" then
				add({ filetype = filetype })
			elseif only == "no" then
				add({})
			end
		end)
	end)
end

---@class HeadersConfig?
---@field code_paths string[]
---@field paths_file string
---@param opts HeadersConfig?
function M.setup(opts)
	M.config = vim.tbl_deep_extend("force", M.default_config, opts or {})
	require("headers.table").set_all(M.config.ignore_filetypes, true)

	local group = vim.api.nvim_create_augroup("headers.nvim", {})

	vim.api.nvim_create_autocmd("InsertEnter", { group = group, callback = warn })
	vim.api.nvim_create_autocmd("InsertLeave", { group = group, callback = warn })
	vim.api.nvim_create_autocmd("TextChangedI", { group = group, callback = warn })
	vim.api.nvim_create_autocmd("TextChanged", { group = group, callback = warn })

	-- In case you move between buffers in insert mode
	vim.api.nvim_create_autocmd("BufEnter", { group = group, callback = warn })
	vim.api.nvim_create_autocmd("BufLeave", { group = group, callback = warn })

	vim.api.nvim_create_user_command("HeadersConfig", function()
		vim.cmd.e(M.config.paths_file)
	end, { desc = "Open paths file" })
end

return M
-- Licensed under the GPL3 or later versions of the GPL license.
-- See the LICENSE file in the project root for more information.
