-- mini.diff draws the inline diff overlay used by review mode (see lua/config/review.lua).
return {
	{
		"echasnovski/mini.nvim",
		lazy = false,
		config = function()
			require("config.review").setup()
		end,
	},
}
