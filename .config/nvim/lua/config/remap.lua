-- Make the space bar the leader key
vim.g.mapleader = " "

-- Replace escape with kj
vim.keymap.set("i", "kj", "<Esc>")

-- Execute Lua
vim.keymap.set("n", "<space><space>x", "<cmd>source %<CR>", { desc = "Run Lua (file)" })
vim.keymap.set("n", "<space>x", ":.lua<CR>", { desc = "Run Lua (line)" })
vim.keymap.set("v", "<space>x", ":lua<CR>", { desc = "Run Lua (selection)" })

vim.keymap.set("n", "<leader>D", "<CMD> NoiceDismiss <CR>", { desc = "Dismiss notification" })

-- Navigation keymaps removed - handled by smart-splits plugin
-- (See .config/nvim/lua/plugins/nvim-tmux-navigator.lua)

-- Arrow keys: jump 5 lines and recenter, for reading through a file
vim.keymap.set({ "n", "x" }, "<Down>", "5jzz", { desc = "Down 5 lines (centered)" })
vim.keymap.set({ "n", "x" }, "<Up>", "5kzz", { desc = "Up 5 lines (centered)" })

-- Tmux sessionizer
vim.keymap.set("n", "<C-f>", "<cmd>silent !tmux neww tmux-sessionizer<CR>", { noremap = true, silent = true })
-- vim.keymap.set("n", "<M-h>", "<cmd>silent !tmux neww tmux-sessionizer -s 0<CR>")
-- vim.keymap.set("n", "<M-t>", "<cmd>silent !tmux neww tmux-sessionizer -s 1<CR>")
-- vim.keymap.set("n", "<M-n>", "<cmd>silent !tmux neww tmux-sessionizer -s 2<CR>")
-- vim.keymap.set("n", "<M-s>", "<cmd>silent !tmux neww tmux-sessionizer -s 3<CR>")
--

-- In the quickfix window, <CR> is used to jump to the error under the
-- cursor, so undefine the mapping there.
-- Added this because pressing enter in the quickfix window wasn't working as expected - it didn't
-- jump to the location in the file.
vim.api.nvim_create_autocmd("BufReadPost", {
	pattern = "quickfix",
	callback = function()
		vim.keymap.set("n", "<CR>", "<CR>", { buffer = true })
	end,
})

-- Close quickfix window
vim.keymap.set("n", "<leader>cc", "<cmd>cclose<CR>", { desc = "Close quickfix" })

-- Close the quickfix window and toggle zen mode
vim.keymap.set("n", "<leader>cz", "<cmd>cclose<CR><cmd>ZenMode<CR>", { desc = "Close quickfix and toggle zen mode" })

-- Use :W as :noau w
vim.api.nvim_create_user_command("W", "noautocmd w <args>", { nargs = "*" })

-- Attach to a debugpy server, e.g. one started by `uv-run-command.sh -d`
vim.keymap.set("n", "<leader>da", function()
	require("dap").run({
		name = "Attach to debugpy",
		type = "python",
		request = "attach",
		connect = {
			host = "127.0.0.1",
			port = 1234,
		},
		justMyCode = false,
	})
end, { desc = "Attach to debugpy (127.0.0.1:1234)" })

-- Toggle render markdown
vim.keymap.set("n", "<leader>mt", "<cmd>RenderMarkdown toggle<CR>", { desc = "Toggle markdown rendering" })

require("config.markdown-folding")
