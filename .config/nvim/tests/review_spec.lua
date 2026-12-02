-- Headless smoke test for review mode. Run from the nvim config directory with:
--   nvim --headless -c "luafile tests/review_spec.lua"

local failures = 0
local function check(name, ok, detail)
	if not ok then
		failures = failures + 1
	end
	io.stdout:write(
		("%s %s%s\n"):format(ok and "ok  " or "FAIL", name, (not ok and detail) and (" -- " .. detail) or "")
	)
end

local repo = vim.fn.tempname()
vim.fn.mkdir(repo .. "/src/deep/only", "p")
local function sh(cmd)
	local res = vim.system({ "sh", "-c", cmd }, { cwd = repo, text = true }):wait()
	assert(res.code == 0, cmd .. ": " .. (res.stderr or ""))
	return vim.trim(res.stdout)
end
local function write(path, lines)
	vim.fn.writefile(lines, repo .. "/" .. path)
end

sh("git init -q -b develop . && git config user.email t@example.com && git config user.name Test")
write("src/keep.lua", { "one", "two", "three" })
write("src/gone.lua", { "bye" })
write("src/deep/only/leaf.lua", { "leaf" })
local long = {}
for i = 1, 200 do
	long[i] = "line " .. i
end
write("src/long.lua", long)
sh("git add -A && git commit -q -m 'initial commit'")
sh("git checkout -q -b feature")
write("src/keep.lua", { "one", "TWO", "three", "four" })
sh("git commit -q -am 'feature: change keep' -m 'A longer body line.'")
local feature_commit = sh("git rev-parse HEAD")
write("src/keep.lua", { "one", "TWO", "three", "four", "five" })
write("src/new.lua", { "fresh" })
long[100], long[150] = "CHANGED 100", "CHANGED 150"
write("src/long.lua", long)
write("src/deep/only/leaf.lua", { "leaf", "more" })
sh("git rm -q src/gone.lua")
repo = vim.uv.fs_realpath(repo)
vim.cmd.cd(repo)

local review = require("config.review")
local diff = require("mini.diff")

local function settle()
	vim.wait(300, function()
		return false
	end)
end
local function statuses()
	local out = {}
	for _, file in ipairs(review._state().files) do
		out[file.path] = file.status
	end
	return out
end
local function sidebar_text()
	return table.concat(vim.api.nvim_buf_get_lines(review._state().buf, 0, -1, false), "\n")
end

-- Outside review mode an ordinary file is untouched.
vim.cmd.edit("src/keep.lua")
local keep_buf = vim.api.nvim_get_current_buf()
settle()
check("no diff outside review mode", diff.get_buf_data(keep_buf) == nil)

-- Working tree.
vim.cmd("Review")
settle()
local got = statuses()
check("working: modified file listed", got["src/keep.lua"] == "M", vim.inspect(got))
check("working: untracked file listed", got["src/new.lua"] == "?", vim.inspect(got))
check("working: deleted file listed", got["src/gone.lua"] == "D", vim.inspect(got))
check("working: sidebar open", vim.api.nvim_win_is_valid(review._state().win))
check("working: file already in the diff stays open and focused", vim.api.nvim_get_current_buf() == keep_buf)
check("working: only the sidebar was added", #vim.api.nvim_tabpage_list_wins(0) == 2)
check("working: single-child dirs folded", sidebar_text():find("deep/only/", 1, true) ~= nil, sidebar_text())
local data = diff.get_buf_data(keep_buf)
check("working: already-open buffer gets overlay", data ~= nil and data.overlay == true)
check("working: reference is HEAD", data ~= nil and data.ref_text == "one\nTWO\nthree\nfour\n", data and data.ref_text)
check("working: hunks found", data ~= nil and #data.hunks == 1, data and vim.inspect(data.hunks))

-- Opening files from the sidebar.
vim.api.nvim_set_current_win(review._state().win)
vim.api.nvim_win_set_cursor(0, { review._state().line_of["src/new.lua"], 0 })
vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<CR>", true, false, true), "x", false)
settle()
local main = review._state().main
local function main_name()
	return vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(main))
end
check("sidebar: <CR> opens the real file", main_name() == repo .. "/src/new.lua", main_name())
check("sidebar: <CR> keeps the cursor in the sidebar", vim.api.nvim_get_current_win() == review._state().win)
data = diff.get_buf_data(vim.api.nvim_win_get_buf(main))
check("sidebar: new file is all added", data ~= nil and data.ref_text == "" and data.hunks[1].type == "add")
check("sidebar: no extra split", #vim.api.nvim_tabpage_list_wins(0) == 2)

-- Previewing scrolls to the first hunk; J/K and <M-j>/<M-k> move the file from the sidebar.
local function press(keys)
	vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "x", false)
	settle()
end
local function topline()
	return vim.fn.getwininfo(main)[1].topline
end
vim.api.nvim_win_set_cursor(0, { review._state().line_of["src/long.lua"], 0 })
press("<CR>")
check("preview: scrolled to the first hunk", topline() == 97, tostring(topline()))
check("preview: cursor still in sidebar", vim.api.nvim_get_current_win() == review._state().win)
press("J")
check("J: scrolls the file down", topline() > 97, tostring(topline()))
press("K")
check("K: scrolls the file up", topline() == 97, tostring(topline()))
press("<M-j>")
check("<M-j>: jumps to the next hunk", topline() == 147, tostring(topline()))
press("<M-k>")
check("<M-k>: jumps to the previous hunk", topline() == 97, tostring(topline()))
check("scrolling: cursor still in sidebar", vim.api.nvim_get_current_win() == review._state().win)
vim.api.nvim_win_set_cursor(main, { 1, 0 })
press("<S-CR>")
check("<S-CR>: focuses the file", vim.api.nvim_get_current_win() == main and main_name() == repo .. "/src/long.lua")
check("<S-CR>: cursor on the first hunk", vim.api.nvim_win_get_cursor(main)[1] == 100)
check("<S-CR>: file is editable", vim.bo.modifiable and vim.bo.buftype == "")

-- ]f walks the changed files, including the deleted one as a read-only snapshot.
local seen = {}
for _ = 1, 5 do
	vim.api.nvim_feedkeys("]f", "x", false)
	settle()
	seen[vim.api.nvim_buf_get_name(0)] = true
end
check("]f: visits the deleted file snapshot", seen["review://HEAD/src/gone.lua"] == true, vim.inspect(seen))
check("]f: visits every file", vim.tbl_count(seen) == 5, vim.inspect(seen))

-- Refresh picks up changes made on disk.
write("src/extra.lua", { "x" })
review.refresh()
settle()
check("refresh: new file appears", statuses()["src/extra.lua"] == "?")
vim.fn.delete(repo .. "/src/extra.lua")

-- Reverting a hunk restores the reference text.
vim.cmd.edit("src/keep.lua")
settle()
vim.api.nvim_win_set_cursor(0, { 5, 0 })
vim.api.nvim_feedkeys("gHgh", "x", false)
settle()
check("gH: reverts a hunk", #vim.api.nvim_buf_get_lines(0, 0, -1, false) == 4)
vim.cmd("silent write")
settle()

-- Commit target: file on disk matches the commit, so the real file is used.
vim.cmd("Review commit " .. feature_commit)
settle()
got = statuses()
check("commit: only its file listed", vim.tbl_count(got) == 1 and got["src/keep.lua"] == "M", vim.inspect(got))
check("commit: message shown", sidebar_text():find("feature: change keep", 1, true) ~= nil, sidebar_text())
data = diff.get_buf_data(keep_buf)
check("commit: reference is the parent", data ~= nil and data.ref_text == "one\ntwo\nthree\n", data and data.ref_text)

-- Reviewing the checked-out commit follows edits made outside Neovim, with no focus change or manual refresh.
write("src/keep.lua", { "one", "TWO", "three", "four", "drifted" })
vim.wait(3500, function()
	return false
end)
data = diff.get_buf_data(keep_buf)
check("commit at HEAD: real file keeps its overlay", data ~= nil and data.overlay == true)
check("commit at HEAD: outside edit is picked up", vim.api.nvim_buf_get_lines(keep_buf, 4, 5, false)[1] == "drifted")
check("commit at HEAD: still diffed against the parent", data ~= nil and data.ref_text == "one\ntwo\nthree\n")
write("src/watched.lua", { "x" })
sh("git add src/watched.lua && git commit -q --amend --no-edit")
vim.wait(3500, function()
	return false
end)
check("commit at HEAD: amended commit is followed", statuses()["src/watched.lua"] == "A", vim.inspect(statuses()))
sh("git reset -q --soft " .. feature_commit .. " && git rm -q --cached src/watched.lua && rm src/watched.lua")

-- An older commit whose files have since changed on disk is shown as read-only snapshots.
vim.cmd("Review commit " .. sh("git rev-list --max-parents=0 HEAD"))
settle()
local name = vim.api.nvim_buf_get_name(0)
check("old commit: snapshot opened", name:find("^review://") ~= nil and not vim.bo.modifiable, name)
data = diff.get_buf_data(0)
check("old commit: snapshot diffed against parent", data ~= nil and data.overlay and data.ref_text == "")
check("old commit: snapshot has filetype", vim.bo.filetype == "lua", vim.bo.filetype)
local snapshot_lines = vim.api.nvim_buf_line_count(0)
vim.cmd("edit")
settle()
data = diff.get_buf_data(0)
check(":e on a snapshot keeps its content", vim.api.nvim_buf_line_count(0) == snapshot_lines and snapshot_lines > 0)
check(":e on a snapshot keeps its diff", data ~= nil and data.overlay == true and not vim.bo.modifiable)
local snapshot_buf = vim.api.nvim_get_current_buf()

-- Branch target: checked-out branch against its merge-base with develop.
vim.cmd("Review branch")
settle()
check("switching target wipes snapshots", not vim.api.nvim_buf_is_valid(snapshot_buf))
got = statuses()
check("branch: title names both branches", sidebar_text():find("feature vs develop", 1, true) ~= nil, sidebar_text())
check(
	"branch: commits and uncommitted work listed",
	got["src/keep.lua"] == "M" and got["src/new.lua"] == "?",
	vim.inspect(got)
)
data = diff.get_buf_data(keep_buf)
check(
	"branch: reference is the merge-base",
	data ~= nil and data.ref_text == "one\ntwo\nthree\n",
	data and data.ref_text
)

-- A branch that is not checked out is shown as snapshots.
sh("git stash -q -u && git checkout -q develop")
vim.cmd("checktime")
vim.cmd("Review branch feature")
settle()
vim.api.nvim_feedkeys("]f", "x", false)
settle()
check("branch: other branch opens a snapshot", vim.api.nvim_buf_get_name(0) == "review://feature/src/keep.lua")

-- Errors leave review mode as it was.
pcall(vim.cmd, "Review commit nosuchrev") -- headless Neovim turns the error notification into a thrown error
check("error: bad commit keeps current review", review._state() ~= nil and review._state().spec.kind == "branch")

-- Closing leaves nothing behind.
local sidebar = review._state().win
vim.cmd("Review close")
settle()
check("close: state cleared", review._state() == nil)
check("close: sidebar gone", not vim.api.nvim_win_is_valid(sidebar))
local leftovers = 0
for _, buf in ipairs(vim.api.nvim_list_bufs()) do
	if diff.get_buf_data(buf) or vim.api.nvim_buf_get_name(buf):find("^review://") then
		leftovers = leftovers + 1
	end
end
check("close: no overlays or snapshots left", leftovers == 0)
check("close: ]f unmapped", vim.fn.maparg("]f", "n") == "")

-- Starting from a buffer that is not in the diff (here a scratch buffer) shows the first changed file in its place.
vim.cmd("only")
local scratch_win = vim.api.nvim_get_current_win()
vim.api.nvim_win_set_buf(scratch_win, vim.api.nvim_create_buf(false, true))
vim.cmd("Review commit " .. feature_commit)
settle()
check(
	"start: first changed file replaces a non-diff buffer",
	vim.api.nvim_buf_get_name(0):find("src/keep.lua", 1, true) ~= nil
)
check("start: it opens in the original window", vim.api.nvim_get_current_win() == scratch_win)
check("start: no extra split", #vim.api.nvim_tabpage_list_wins(0) == 2)
vim.api.nvim_set_current_win(review._state().win)
vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<CR>", true, false, true), "x", false)
settle()
check("start: sidebar open reuses that window", vim.api.nvim_win_get_buf(scratch_win) ~= review._state().buf)
check("start: still no extra split", #vim.api.nvim_tabpage_list_wins(0) == 2)
vim.cmd("Review close")
settle()

vim.fn.delete(repo, "rf")
io.stdout:write(failures == 0 and "ALL PASSED\n" or (failures .. " FAILED\n"))
vim.cmd(failures == 0 and "qall!" or "cquit!")
