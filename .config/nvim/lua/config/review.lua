-- Review mode: a sidebar tree of changed files plus an inline diff overlay (mini.diff) on the real buffers.
--
--   :Review                  uncommitted changes (staged, unstaged and untracked) against HEAD
--   :Review commit [rev]     one commit against its parent (no rev: pick from this branch's commits; :Review! for all)
--   :Review branch [name]    a branch against its merge-base with the base branch (no name: current branch)
--   :Review close
--
-- The base branch is `vim.g.review_base_branch`, else develop, else the remote default, else main/master.

local M = {}

local SIDEBAR_WIDTH = 36
local SCROLL_STEP = 5
local WATCH_INTERVAL_MS = 2000
-- How strongly added lines are tinted green, from 0 (invisible) to 1 (solid).
local ADD_TINT = 0.1
local ns = vim.api.nvim_create_namespace("review")

-- Active review, or nil when review mode is off.
local state = nil

---------------------------------------------------------------------------------------------------------------------
-- Git helpers
---------------------------------------------------------------------------------------------------------------------

local function git(root, args)
	local cmd = { "git", "-c", "core.quotepath=false" }
	vim.list_extend(cmd, args)
	local res = vim.system(cmd, { cwd = root, text = true }):wait()
	return res.stdout or "", res.code == 0
end

local function git_line(root, args)
	local out, ok = git(root, args)
	if not ok then
		return nil
	end
	return (out:gsub("%s+$", ""))
end

local function lines_of(text)
	local lines = vim.split(text, "\n", { plain = true })
	if lines[#lines] == "" then
		table.remove(lines)
	end
	return lines
end

local function find_root()
	local dir = vim.fn.expand("%:p:h")
	if dir == "" or vim.bo.buftype ~= "" or vim.fn.isdirectory(dir) == 0 then
		dir = vim.fn.getcwd()
	end
	return git_line(dir, { "rev-parse", "--show-toplevel" })
end

local function rev_exists(root, rev)
	return git_line(root, { "rev-parse", "--verify", "--quiet", rev .. "^{commit}" }) ~= nil
end

local function empty_tree(root)
	return git_line(root, { "hash-object", "-t", "tree", "/dev/null" })
end

local function base_branch(root)
	local candidates = {}
	if vim.g.review_base_branch then
		table.insert(candidates, vim.g.review_base_branch)
	end
	table.insert(candidates, "develop")
	local remote_default = git_line(root, { "symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD" })
	if remote_default then
		table.insert(candidates, remote_default)
	end
	vim.list_extend(candidates, { "main", "master" })
	for _, name in ipairs(candidates) do
		for _, rev in ipairs({ name, "origin/" .. name }) do
			if rev_exists(root, rev) then
				return rev
			end
		end
	end
end

local function short(rev)
	return rev:match("^%x+$") and #rev == 40 and rev:sub(1, 8) or rev
end

--- Parse `git diff --name-status` output into a list of { path, status, old_path }.
local function parse_name_status(out)
	local files = {}
	for _, line in ipairs(lines_of(out)) do
		local parts = vim.split(line, "\t", { plain = true })
		local status = parts[1]:sub(1, 1)
		if (status == "R" or status == "C") and parts[3] then
			table.insert(files, { status = status, old_path = status == "R" and parts[2] or nil, path = parts[3] })
		elseif parts[2] then
			table.insert(files, { status = status == "T" and "M" or status, path = parts[2] })
		end
	end
	return files
end

local function untracked(root)
	local files = {}
	for _, path in ipairs(lines_of(git(root, { "ls-files", "--others", "--exclude-standard" }))) do
		table.insert(files, { status = "?", path = path })
	end
	return files
end

--- Work out what a review target means: its base, its changed files and its header text.
---
--- `target` is nil when the working tree itself is under review, so real files can always be opened.
local function load(spec, root)
	local data = { root = root, header = {} }

	if spec.kind == "working" then
		data.base = rev_exists(root, "HEAD") and "HEAD" or empty_tree(root)
		data.title = "Uncommitted changes"
		data.files = parse_name_status(git(root, { "diff", "--name-status", data.base }))
		vim.list_extend(data.files, untracked(root))
	elseif spec.kind == "commit" then
		if not rev_exists(root, spec.arg) then
			return nil, "Unknown commit: " .. spec.arg
		end
		local head = git_line(root, { "rev-parse", "--verify", "--quiet", "HEAD" })
		if spec.follow_head and head and head ~= spec.arg then
			-- The reviewed commit was HEAD and has been amended (same parent, new hash): follow it.
			local function parent(rev)
				return git_line(root, { "rev-parse", "--verify", "--quiet", rev .. "^" })
			end
			if parent(head) == parent(spec.arg) then
				spec.arg = head
			end
		end
		data.target = spec.arg
		data.at_head = head == spec.arg
		data.base = rev_exists(root, spec.arg .. "^") and (spec.arg .. "^") or empty_tree(root)
		data.title = "Commit " .. short(spec.arg)
		data.header = lines_of(git(root, { "show", "-s", "--format=%an, %ar%n%s", spec.arg }))
		data.message = { "show", "--no-patch", "--no-show-signature", spec.arg }
		data.files = parse_name_status(git(root, { "diff", "--name-status", data.base, spec.arg }))
	elseif spec.kind == "branch" then
		local current = git_line(root, { "rev-parse", "--abbrev-ref", "HEAD" })
		local branch = spec.arg or current
		if not branch or not rev_exists(root, branch) then
			return nil, "Unknown branch: " .. tostring(branch)
		end
		local against = base_branch(root)
		if not against then
			return nil, "No base branch found (set vim.g.review_base_branch)"
		end
		data.base = git_line(root, { "merge-base", against, branch })
		if not data.base then
			return nil, ("%s and %s share no history"):format(branch, against)
		end
		data.title = ("%s vs %s"):format(branch, against)
		data.header = lines_of(git(root, { "log", "--format=%h %s", data.base .. ".." .. branch }))
		data.message = { "log", "--no-show-signature", data.base .. ".." .. branch }
		if branch == current then
			-- The branch is checked out: review the working tree, so uncommitted work shows too.
			data.files = parse_name_status(git(root, { "diff", "--name-status", data.base }))
			vim.list_extend(data.files, untracked(root))
		else
			data.target = branch
			data.files = parse_name_status(git(root, { "diff", "--name-status", data.base, branch }))
		end
	end

	data.by_abs = {}
	for _, file in ipairs(data.files) do
		data.by_abs[root .. "/" .. file.path] = file
	end
	return data
end

--- Whether the file on disk is the version under review, so the real, editable file can be shown.
local function is_live(file)
	if file.live == nil then
		if file.status == "D" then
			file.live = false
		elseif not state.target then
			file.live = true
		elseif state.at_head then
			-- The commit is checked out: show the real file, so edits made on top of it appear in the diff as they happen.
			file.live = vim.uv.fs_stat(state.root .. "/" .. file.path) ~= nil
		else
			local wanted = git_line(state.root, { "rev-parse", state.target .. ":" .. file.path })
			local on_disk = git_line(state.root, { "hash-object", "--", file.path })
			file.live = wanted ~= nil and wanted == on_disk
		end
	end
	return file.live
end

local function ref_text(file)
	if file.status == "A" or file.status == "?" then
		return ""
	end
	local out, ok = git(state.root, { "show", state.base .. ":" .. (file.old_path or file.path) })
	return ok and out or ""
end

---------------------------------------------------------------------------------------------------------------------
-- Highlights
---------------------------------------------------------------------------------------------------------------------

local function blend(fg, bg, alpha)
	local function channel(shift)
		local f, b = bit.band(bit.rshift(fg, shift), 255), bit.band(bit.rshift(bg, shift), 255)
		return math.floor(f * alpha + b * (1 - alpha) + 0.5)
	end
	return channel(16) * 65536 + channel(8) * 256 + channel(0)
end

local function set_highlights()
	local function fg_of(name, fallback)
		return vim.api.nvim_get_hl(0, { name = name, link = false }).fg or fallback
	end
	local dark = vim.o.background == "dark"
	-- With a transparent background Normal has no colour of its own, so tint from the cursorline colour instead.
	local bg = vim.api.nvim_get_hl(0, { name = "Normal", link = false }).bg
		or vim.api.nvim_get_hl(0, { name = "CursorLine", link = false }).bg
		or (dark and 0x1e1e2e or 0xffffff)
	local green = fg_of("Added", dark and 0xa6e3a1 or 0x40a02b)
	local red = fg_of("Removed", dark and 0xf38ba8 or 0xd20f39)

	local hl = vim.api.nvim_set_hl
	hl(0, "ReviewAdd", { bg = blend(green, bg, ADD_TINT) })
	hl(0, "ReviewAddStrong", { bg = blend(green, bg, ADD_TINT + 0.2) })
	hl(0, "ReviewDelete", { fg = red, bg = blend(red, bg, 0.16) })
	hl(0, "ReviewDeleteStrong", { fg = red, bg = blend(red, bg, 0.36) })

	hl(0, "MiniDiffOverAdd", { link = "ReviewAdd" })
	hl(0, "MiniDiffOverContextBuf", { link = "ReviewAdd" })
	hl(0, "MiniDiffOverChangeBuf", { link = "ReviewAddStrong" })
	hl(0, "MiniDiffOverDelete", { link = "ReviewDelete" })
	hl(0, "MiniDiffOverContext", { link = "ReviewDelete" })
	hl(0, "MiniDiffOverChange", { link = "ReviewDeleteStrong" })
end

---------------------------------------------------------------------------------------------------------------------
-- Diff overlay on buffers
---------------------------------------------------------------------------------------------------------------------

--- The changed file a buffer shows, or nil if the buffer is not part of the review.
local function file_for_buf(buf)
	if not state or not vim.api.nvim_buf_is_valid(buf) then
		return nil
	end
	if state.snapshots[buf] then
		return state.snapshots[buf]
	end
	local name = vim.api.nvim_buf_get_name(buf)
	if name == "" or vim.bo[buf].buftype ~= "" then
		return nil
	end
	local file = state.by_abs[vim.uv.fs_realpath(name) or name]
	if file and is_live(file) then
		return file
	end
end

local HUNK_MAPS = { ["]h"] = "next", ["[h"] = "prev", ["]H"] = "last", ["[H"] = "first" }

local function set_buf_maps(buf)
	if vim.b[buf].review_maps then
		return
	end
	vim.b[buf].review_maps = true
	local diff = require("mini.diff")
	for lhs, direction in pairs(HUNK_MAPS) do
		vim.keymap.set({ "n", "x" }, lhs, function()
			diff.goto_hunk(direction)
		end, { buffer = buf, desc = "Review: " .. direction .. " hunk" })
	end
	if vim.bo[buf].modifiable then
		vim.keymap.set({ "n", "x" }, "gH", function()
			return diff.operator("reset")
		end, { buffer = buf, expr = true, desc = "Review: revert hunks" })
		vim.keymap.set("o", "gh", "<Cmd>lua MiniDiff.textobject()<CR>", { buffer = buf, desc = "Review: hunk" })
	end
end

local function del_buf_maps(buf)
	if not (vim.api.nvim_buf_is_valid(buf) and vim.b[buf].review_maps) then
		return
	end
	vim.b[buf].review_maps = nil
	for lhs in pairs(HUNK_MAPS) do
		pcall(vim.keymap.del, { "n", "x" }, lhs, { buffer = buf })
	end
	pcall(vim.keymap.del, { "n", "x" }, "gH", { buffer = buf })
	pcall(vim.keymap.del, "o", "gh", { buffer = buf })
end

--- Give an enabled buffer its reference text and switch the overlay on.
local function apply_ref(buf)
	local diff = require("mini.diff")
	local file = file_for_buf(buf)
	if not file or not diff.get_buf_data(buf) then
		return
	end
	state.ready[buf] = nil
	diff.set_ref_text(buf, ref_text(file))
	if not diff.get_buf_data(buf).overlay then
		diff.toggle_overlay(buf)
	end
	set_buf_maps(buf)
	state.attached[buf] = true
end

-- mini.diff source: attaches only to buffers that are part of the active review.
local source = {
	name = "review",
	attach = function(buf)
		if not file_for_buf(buf) then
			return false
		end
		vim.schedule(function()
			apply_ref(buf)
		end)
	end,
	detach = function(buf)
		if state then
			state.ready[buf], state.pending[buf] = nil, nil
		end
		del_buf_maps(buf)
	end,
}

--- Bring every loaded buffer in line with the current file list.
local function sync_buffers()
	local diff = require("mini.diff")
	for _, buf in ipairs(vim.api.nvim_list_bufs()) do
		if vim.api.nvim_buf_is_loaded(buf) then
			local wanted = file_for_buf(buf) ~= nil and not vim.b[buf].review_deleted
			if wanted and diff.get_buf_data(buf) then
				apply_ref(buf)
			elseif wanted then
				diff.enable(buf)
			elseif state.attached[buf] then
				state.attached[buf] = nil
				diff.disable(buf)
			end
		end
	end
end

---------------------------------------------------------------------------------------------------------------------
-- Sidebar
---------------------------------------------------------------------------------------------------------------------

local function truncate(text, width)
	if vim.fn.strdisplaywidth(text) <= width then
		return text
	end
	local chars = vim.fn.strchars(text)
	while chars > 0 and vim.fn.strdisplaywidth(vim.fn.strcharpart(text, 0, chars)) > width - 1 do
		chars = chars - 1
	end
	return vim.fn.strcharpart(text, 0, chars) .. "…"
end

local function build_tree(files)
	local root = { dirs = {}, files = {} }
	for _, file in ipairs(files) do
		local node = root
		local parts = vim.split(file.path, "/", { plain = true })
		for i = 1, #parts - 1 do
			node.dirs[parts[i]] = node.dirs[parts[i]] or { dirs = {}, files = {} }
			node = node.dirs[parts[i]]
		end
		table.insert(node.files, { name = parts[#parts], file = file })
	end
	return root
end

local STATUS_HL = { A = "Added", ["?"] = "Added", D = "Removed", M = "Changed", R = "Changed", C = "Changed" }

local function render()
	if not (state and vim.api.nvim_buf_is_valid(state.buf)) then
		return
	end
	local lines, marks = {}, {}
	state.line_map, state.line_of, state.order = {}, {}, {}

	local function add(text, hl, hl_end)
		table.insert(lines, text)
		if hl then
			table.insert(marks, { #lines - 1, hl, hl_end })
		end
	end

	add(state.title, "Title")
	-- One line each: the full text is a keypress away (see show_message).
	for _, raw in ipairs(state.header) do
		add(truncate(raw, SIDEBAR_WIDTH - 2), "Comment")
	end
	local count = #state.files
	add(("%d file%s changed"):format(count, count == 1 and "" or "s"), "Comment")
	add(string.rep("─", SIDEBAR_WIDTH), "WinSeparator")

	local function walk(node, depth, prefix, visible)
		local indent = string.rep("  ", depth)
		local names = vim.tbl_keys(node.dirs)
		table.sort(names)
		for _, name in ipairs(names) do
			-- Fold chains of single-child directories into one line.
			local child, label = node.dirs[name], name
			while #child.files == 0 and vim.tbl_count(child.dirs) == 1 do
				local only = next(child.dirs)
				label, child = label .. "/" .. only, child.dirs[only]
			end
			local key = prefix .. label
			local collapsed = state.collapsed[key]
			if visible then
				add(("%s%s %s/"):format(indent, collapsed and "▸" or "▾", label), "Directory")
				state.line_map[#lines] = { dir = key }
			end
			walk(child, depth + 1, key .. "/", visible and not collapsed)
		end
		table.sort(node.files, function(a, b)
			return a.name < b.name
		end)
		for _, entry in ipairs(node.files) do
			table.insert(state.order, entry.file)
			if visible then
				add(
					("%s%s %s"):format(indent, entry.file.status, entry.name),
					STATUS_HL[entry.file.status],
					#indent + 1
				)
				state.line_map[#lines] = { file = entry.file }
				state.line_of[entry.file.path] = #lines
			end
		end
	end
	walk(build_tree(state.files), 0, "", true)

	vim.bo[state.buf].modifiable = true
	vim.api.nvim_buf_set_lines(state.buf, 0, -1, false, lines)
	vim.bo[state.buf].modifiable = false
	vim.api.nvim_buf_clear_namespace(state.buf, ns, 0, -1)
	for _, mark in ipairs(marks) do
		local row, hl, hl_end = mark[1], mark[2], mark[3]
		vim.api.nvim_buf_set_extmark(state.buf, ns, row, 0, { end_col = hl_end or #lines[row + 1], hl_group = hl })
	end
end

local function sidebar_win()
	if state and state.win and vim.api.nvim_win_is_valid(state.win) then
		return state.win
	end
end

local function main_win()
	local function usable(win)
		if
			not vim.api.nvim_win_is_valid(win)
			or win == state.win
			or vim.api.nvim_win_get_config(win).relative ~= ""
		then
			return false
		end
		-- The window review mode was started from is always reused, whatever it shows (a dashboard, Oil, ...).
		local buf = vim.api.nvim_win_get_buf(win)
		return win == state.main or vim.bo[buf].buftype == "" or state.snapshots[buf] ~= nil
	end
	local candidates = { vim.api.nvim_get_current_win(), state.main, vim.fn.win_getid(vim.fn.winnr("#")) }
	vim.list_extend(candidates, vim.api.nvim_tabpage_list_wins(0))
	for _, win in ipairs(candidates) do
		if usable(win) then
			return win
		end
	end
	vim.cmd("botright vnew")
	local win = vim.api.nvim_get_current_win()
	state.main = win
	if sidebar_win() then
		vim.api.nvim_win_set_width(state.win, SIDEBAR_WIDTH)
	end
	return win
end

--- Show a read-only copy of a file at a revision, for versions that are not what is on disk.
--- Fill a snapshot buffer with its file's content. Also run when the buffer is re-read (`:e`), which resets it.
local function fill_snapshot(buf)
	local file = state.snapshots[buf]
	local deleted = file.status == "D"
	local rev = deleted and state.base or state.target
	local lines = lines_of(git(state.root, { "show", rev .. ":" .. file.path }))
	vim.bo[buf].modifiable = true
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.bo[buf].buftype = "nowrite"
	vim.bo[buf].swapfile = false
	vim.bo[buf].modified = false
	vim.bo[buf].modifiable = false
	local filetype = vim.filetype.match({ filename = file.path, buf = buf })
	if filetype then
		vim.bo[buf].filetype = filetype
	end

	if deleted then
		vim.b[buf].review_deleted = true
		for row = 0, #lines - 1 do
			vim.api.nvim_buf_set_extmark(buf, ns, row, 0, { line_hl_group = "ReviewDelete" })
		end
	else
		require("mini.diff").enable(buf)
	end
end

--- Show a read-only copy of a file at a revision, for versions that are not what is on disk.
local function show_snapshot(file)
	local rev = file.status == "D" and state.base or state.target
	local name = ("review://%s/%s"):format(short(rev), file.path)
	for buf in pairs(state.snapshots) do
		if vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_get_name(buf) == name then
			vim.api.nvim_win_set_buf(0, buf)
			return
		end
	end

	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_name(buf, name)
	state.snapshots[buf] = file
	vim.api.nvim_win_set_buf(0, buf)
	fill_snapshot(buf)
end

--- Run `fn` once mini.diff has computed the hunks of `buf` against its current reference text.
local function when_diffed(buf, fn)
	if vim.b[buf].review_deleted or state.ready[buf] then
		fn()
	else
		state.pending[buf] = fn
	end
end

--- Put the cursor of `win` on `line` and scroll so it sits a few lines below the top of the window.
local function reveal(win, line)
	if not vim.api.nvim_win_is_valid(win) then
		return
	end
	line = math.min(math.max(line, 1), vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win)))
	vim.api.nvim_win_call(win, function()
		vim.fn.winrestview({ lnum = line, col = 0, topline = math.max(line - 3, 1) })
	end)
end

--- Open a changed file in the main window, scrolled to its first hunk. With `focus` false the cursor stays put.
local function open_file(file, focus)
	local back = vim.api.nvim_get_current_win()
	local win = main_win()
	vim.api.nvim_set_current_win(win)
	if is_live(file) then
		-- Re-running :edit on the file already shown would reload it and restart its diff.
		local path = state.root .. "/" .. file.path
		if vim.api.nvim_buf_get_name(0) ~= path then
			vim.cmd.edit(vim.fn.fnameescape(path))
		end
		require("mini.diff").enable(0)
	else
		show_snapshot(file)
	end
	local buf = vim.api.nvim_get_current_buf()
	state.current = file.path
	local line = state.line_of[file.path]
	if line and sidebar_win() then
		vim.api.nvim_win_set_cursor(state.win, { line, 0 })
	end
	if not focus and back ~= win and vim.api.nvim_win_is_valid(back) then
		vim.api.nvim_set_current_win(back)
	end

	when_diffed(buf, function()
		if not state or not vim.api.nvim_win_is_valid(win) or vim.api.nvim_win_get_buf(win) ~= buf then
			return
		end
		local data = require("mini.diff").get_buf_data(buf)
		local hunk = data and data.hunks and data.hunks[1]
		reveal(win, hunk and hunk.buf_start or 1)
	end)
end

--- Scroll the main window by `count` lines (negative scrolls up) without leaving the current window.
local function scroll_main(count)
	local win = state and state.main
	if not win or not vim.api.nvim_win_is_valid(win) then
		return
	end
	local key = count > 0 and "<C-e>" or "<C-y>"
	vim.api.nvim_win_call(win, function()
		vim.cmd(('execute "normal! %d\\%s"'):format(math.abs(count), key))
	end)
end

--- Move the main window to its next or previous hunk without leaving the current window.
local function hunk_main(direction)
	local win = state and state.main
	if not win or not vim.api.nvim_win_is_valid(win) then
		return
	end
	local ok = false
	vim.api.nvim_win_call(win, function()
		ok = pcall(require("mini.diff").goto_hunk, direction)
	end)
	if ok then
		reveal(win, vim.api.nvim_win_get_cursor(win)[1])
	end
end

local function step_file(delta)
	if not state or #state.order == 0 then
		return
	end
	local here = file_for_buf(vim.api.nvim_get_current_buf())
	local path = here and here.path or state.current
	local index = delta > 0 and 0 or 1
	for i, file in ipairs(state.order) do
		if file.path == path then
			index = i
		end
	end
	open_file(state.order[(index + delta - 1) % #state.order + 1], true)
end

--- Show the full commit message (or the branch's full log) in a floating window.
local function show_message()
	if not state.message then
		return vim.notify("Review: no commit message for uncommitted changes", vim.log.levels.INFO)
	end
	local lines = lines_of(git(state.root, state.message))
	local width = math.min(100, vim.o.columns - 8)
	vim.lsp.util.open_floating_preview(lines, "git", {
		border = "rounded",
		title = " " .. state.title .. " ",
		focus_id = "review_message",
		max_width = width,
		max_height = math.floor(vim.o.lines * 0.7),
		wrap = true,
	})
end

local function open_sidebar()
	state.buf = vim.api.nvim_create_buf(false, true)
	vim.bo[state.buf].bufhidden = "wipe"
	vim.bo[state.buf].filetype = "review"
	vim.cmd("topleft " .. SIDEBAR_WIDTH .. "vsplit")
	state.win = vim.api.nvim_get_current_win()
	vim.api.nvim_win_set_buf(state.win, state.buf)
	for option, value in pairs({
		number = false,
		relativenumber = false,
		signcolumn = "no",
		foldcolumn = "0",
		wrap = false,
		cursorline = true,
		winfixwidth = true,
		list = false,
	}) do
		vim.api.nvim_set_option_value(option, value, { win = state.win, scope = "local" })
	end

	local function map(lhs, fn, desc)
		vim.keymap.set("n", lhs, fn, { buffer = state.buf, nowait = true, desc = desc })
	end
	local function activate(focus)
		return function()
			local entry = state.line_map[vim.api.nvim_win_get_cursor(0)[1]]
			if entry and entry.file then
				open_file(entry.file, focus)
			elseif entry then
				state.collapsed[entry.dir] = not state.collapsed[entry.dir] or nil
				render()
			end
		end
	end
	map("<CR>", activate(false), "Review: preview file (stay in sidebar) or fold directory")
	map("<Tab>", activate(false), "Review: preview file (stay in sidebar) or fold directory")
	map("<S-CR>", activate(true), "Review: open file at its first hunk")
	map("o", activate(true), "Review: open file at its first hunk")
	local function bind(fn, arg)
		return function()
			fn(arg)
		end
	end
	map("J", bind(scroll_main, SCROLL_STEP), "Review: scroll file down")
	map("K", bind(scroll_main, -SCROLL_STEP), "Review: scroll file up")
	map("<M-j>", bind(hunk_main, "next"), "Review: next hunk in file")
	map("<M-k>", bind(hunk_main, "prev"), "Review: previous hunk in file")
	map("]h", bind(hunk_main, "next"), "Review: next hunk in file")
	map("[h", bind(hunk_main, "prev"), "Review: previous hunk in file")
	map("m", show_message, "Review: show full commit message")
	map("R", M.refresh, "Review: refresh")
	map("q", M.close, "Review: close")
end

---------------------------------------------------------------------------------------------------------------------
-- Entry points
---------------------------------------------------------------------------------------------------------------------

local function notify_error(message)
	vim.notify("Review: " .. message, vim.log.levels.ERROR)
end

--- Poll for changes made outside Neovim, so the review follows edits and commits as they happen.
---
--- Changed files are re-read into their buffers (which re-diffs them); the file list is only rebuilt when
--- `git status` or HEAD actually changes.
local function start_watching()
	local timer = assert(vim.uv.new_timer())
	state.timer = timer
	local status = { "git", "--no-optional-locks", "status", "--porcelain=v2", "--branch", "--untracked-files=all" }
	local last = vim.system(status, { cwd = state.root, text = true }):wait().stdout
	local busy = false
	timer:start(WATCH_INTERVAL_MS, WATCH_INTERVAL_MS, function()
		if busy then
			return
		end
		busy = true
		local root = state and state.root
		if not root or state.timer ~= timer then
			return
		end
		vim.system(status, { cwd = root, text = true }, function(res)
			vim.schedule(function()
				busy = false
				if not state or state.timer ~= timer then
					return
				end
				if vim.fn.getcmdwintype() == "" and vim.fn.mode() ~= "c" then
					vim.cmd("silent! checktime")
				end
				if res.code == 0 and res.stdout ~= last then
					last = res.stdout
					M.refresh()
				end
			end)
		end)
	end)
end

function M.refresh()
	if not state then
		return
	end
	local data, err = load(state.spec, state.root)
	if not data then
		return notify_error(err)
	end
	for key, value in pairs(data) do
		state[key] = value
	end
	render()
	sync_buffers()
end

function M.close()
	if not state then
		return
	end
	local old = state
	state = nil
	if old.timer then
		old.timer:stop()
		old.timer:close()
	end
	pcall(vim.api.nvim_del_augroup_by_name, "ReviewMode")
	pcall(vim.keymap.del, "n", "]f")
	pcall(vim.keymap.del, "n", "[f")

	local diff = require("mini.diff")
	for buf in pairs(old.attached) do
		if vim.api.nvim_buf_is_valid(buf) then
			diff.disable(buf)
		end
	end
	for buf in pairs(old.snapshots) do
		if vim.api.nvim_buf_is_valid(buf) then
			-- Keep the window layout: swap the snapshot out for an empty buffer before wiping it.
			for _, win in ipairs(vim.fn.win_findbuf(buf)) do
				vim.api.nvim_win_set_buf(win, vim.api.nvim_create_buf(true, false))
			end
			vim.api.nvim_buf_delete(buf, { force = true })
		end
	end
	if old.win and vim.api.nvim_win_is_valid(old.win) then
		if #vim.api.nvim_tabpage_list_wins(0) == 1 then
			vim.cmd("enew")
		else
			vim.api.nvim_win_close(old.win, true)
		end
	end
end

--- Start (or switch) a review. `spec` is { kind = "working" | "commit" | "branch", arg = string | nil }.
function M.start(spec)
	local root = find_root()
	if not root then
		return notify_error("not in a git repository")
	end
	if spec.kind == "commit" then
		-- Pin the commit, so the review does not drift if HEAD moves.
		spec.arg = git_line(root, { "rev-parse", "--verify", "--quiet", spec.arg .. "^{commit}" }) or spec.arg
		spec.follow_head = spec.arg == git_line(root, { "rev-parse", "--verify", "--quiet", "HEAD" })
	end
	local data, err = load(spec, root)
	if not data then
		return notify_error(err)
	end

	M.close()
	local origin = vim.api.nvim_get_current_win()
	state = vim.tbl_extend(
		"force",
		data,
		{ spec = spec, attached = {}, snapshots = {}, collapsed = {}, main = origin, ready = {}, pending = {} }
	)
	open_sidebar()
	render()
	sync_buffers()

	-- Keep the file being edited if it is part of the diff; otherwise show the first changed file in its place.
	local here = file_for_buf(vim.api.nvim_win_get_buf(origin))
	if here then
		vim.api.nvim_set_current_win(origin)
		state.current = here.path
		if state.line_of[here.path] then
			vim.api.nvim_win_set_cursor(state.win, { state.line_of[here.path], 0 })
		end
	elseif state.order[1] then
		open_file(state.order[1], true)
	end

	vim.keymap.set("n", "]f", function()
		step_file(1)
	end, { desc = "Review: next changed file" })
	vim.keymap.set("n", "[f", function()
		step_file(-1)
	end, { desc = "Review: previous changed file" })

	local group = vim.api.nvim_create_augroup("ReviewMode", { clear = true })
	vim.api.nvim_create_autocmd("User", {
		group = group,
		pattern = "MiniDiffUpdated",
		callback = function(args)
			if not state then
				return
			end
			state.ready[args.buf] = true
			local fn = state.pending[args.buf]
			state.pending[args.buf] = nil
			if fn then
				vim.schedule(fn)
			end
		end,
	})
	vim.api.nvim_create_autocmd({ "FocusGained", "TermLeave" }, {
		group = group,
		callback = function()
			if vim.fn.getcmdwintype() == "" then
				vim.cmd("silent! checktime")
			end
			M.refresh()
		end,
	})
	vim.api.nvim_create_autocmd("BufReadCmd", {
		group = group,
		pattern = "review://*",
		callback = function(args)
			if state and state.snapshots[args.buf] then
				fill_snapshot(args.buf)
			end
		end,
	})
	start_watching()
	vim.api.nvim_create_autocmd("BufWritePost", { group = group, callback = vim.schedule_wrap(M.refresh) })
	vim.api.nvim_create_autocmd("WinClosed", {
		group = group,
		pattern = tostring(state.win),
		callback = vim.schedule_wrap(M.close),
	})

	if #state.files == 0 then
		vim.notify("Review: no changes", vim.log.levels.INFO)
	end
end

--- Pick a commit to review. Only the commits the current branch has on top of the base branch are offered, unless
--- `all` is set or the branch has no commits of its own (for example when on the base branch itself).
function M.pick_commit(all)
	local root = find_root()
	if not root then
		return notify_error("not in a git repository")
	end

	local range, title = nil, "Review commit (all)"
	local against = not all and base_branch(root)
	local fork = against and git_line(root, { "merge-base", against, "HEAD" })
	if fork and tonumber(git_line(root, { "rev-list", "--count", fork .. "..HEAD" }) or 0) > 0 then
		range, title = fork .. "..HEAD", ("Review commit (since %s)"):format(against)
	end

	if _G.Snacks and Snacks.picker then
		-- Searchable log with a preview of each commit. `confirm` must be overridden: the default checks the commit out.
		return Snacks.picker.git_log({
			title = title,
			cwd = root,
			cmd_args = range and { range } or nil,
			-- List on the left, preview on the right (snacks stacks them in narrow terminals). No search box: the
			-- list has focus, so j/k move through the commits.
			layout = { preset = "default", hidden = { "input" } },
			focus = "list",
			-- Commit details and message only, without the diff.
			preview = function(ctx)
				local show = { "git", "-C", root, "show", "--no-patch", "--no-show-signature", ctx.item.commit }
				require("snacks.picker.preview").cmd(show, ctx, { ft = "git" })
			end,
			confirm = function(picker, item)
				picker:close()
				if item and item.commit then
					vim.schedule(function()
						M.start({ kind = "commit", arg = item.commit })
					end)
				end
			end,
		})
	end
	local log = { "log", "--format=%h %s" }
	table.insert(log, range or "-30")
	vim.ui.select(lines_of(git(root, log)), { prompt = title }, function(choice)
		if choice then
			M.start({ kind = "commit", arg = choice:match("^%S+") })
		end
	end)
end

local function command(opts)
	local kind, arg = opts.fargs[1], opts.fargs[2]
	if kind == nil then
		if state and state.spec.kind == "working" and sidebar_win() then
			vim.api.nvim_set_current_win(state.win)
			M.refresh()
		else
			M.start({ kind = "working" })
		end
	elseif kind == "close" then
		M.close()
	elseif kind == "commit" and not arg then
		M.pick_commit(opts.bang)
	elseif kind == "commit" or kind == "branch" then
		M.start({ kind = kind, arg = arg })
	else
		notify_error("unknown target '" .. kind .. "' (expected commit, branch or close)")
	end
end

local function complete(arg_lead, cmdline)
	local words = vim.split(cmdline, "%s+")
	if #words <= 2 then
		return vim.tbl_filter(function(word)
			return vim.startswith(word, arg_lead)
		end, { "commit", "branch", "close" })
	end
	if words[2] == "branch" then
		local pattern = "refs/heads/" .. arg_lead .. "*"
		return lines_of(git(vim.fn.getcwd(), { "for-each-ref", "--format=%(refname:short)", pattern }))
	end
	return {}
end

function M.setup()
	require("mini.diff").setup({
		source = source,
		-- Review buffers get buffer-local mappings instead, so ordinary files are left alone.
		mappings = {
			apply = "",
			reset = "",
			textobject = "",
			goto_first = "",
			goto_prev = "",
			goto_next = "",
			goto_last = "",
		},
		options = { wrap_goto = true },
	})

	set_highlights()
	vim.api.nvim_create_autocmd("ColorScheme", {
		group = vim.api.nvim_create_augroup("ReviewHighlights", { clear = true }),
		callback = set_highlights,
	})

	vim.api.nvim_create_user_command("Review", command, {
		nargs = "*",
		bang = true,
		complete = complete,
		desc = "Review changes: [commit [rev] | branch [name] | close]",
	})

	local map = vim.keymap.set
	map("n", "<leader>dr", "<Cmd>Review<CR>", { desc = "Review uncommitted changes" })
	map("n", "<leader>dc", "<Cmd>Review commit<CR>", { desc = "Review a commit from this branch" })
	map("n", "<leader>dC", "<Cmd>Review! commit<CR>", { desc = "Review any commit" })
	map("n", "<leader>db", "<Cmd>Review branch<CR>", { desc = "Review current branch vs base" })
	map("n", "<leader>dx", "<Cmd>Review close<CR>", { desc = "Close review" })
end

-- Exposed for tests.
M._state = function()
	return state
end

return M
