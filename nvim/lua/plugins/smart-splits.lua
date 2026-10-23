return {
  "mrjones2014/smart-splits.nvim",
  lazy = false,
  dependencies = {
    {
      "smart-splits-nvim/backend-kitty",
      module = "smart-splits-backend-kitty",
    },
  },
  config = function()
    require("smart-splits").setup {
      -- Kitty integration
      mux = { backend = "smart-splits-backend-kitty" },
      -- Don't wrap around when at edge
      move = { at_edge = "stop" },
    }
  end,
}
