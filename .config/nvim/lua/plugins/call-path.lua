return {
	dir = "~/projects/call-path.nvim",
	enabled = false,
	config = function()
		require("call-path").setup()

		vim.keymap.set("n", "<leader>cpa", "<Cmd>CallPathAddEntryHere<CR>", { desc = "Add call path entry point" })
		vim.keymap.set("n", "<leader>cpt", "<Cmd>CallPathTrace<CR>", { desc = "Trace call path" })
		vim.keymap.set("n", "<leader>c,", "<Cmd>CallPathCaller<CR>", { desc = "Go to caller" })
	end,
}
