return {
  "lionyxml/gitlineage.nvim",
  lazy = false,
  config = function()
    require("gitlineage").setup {
      keymap = "<leader>gl",
      keys = {
        open_diff = nil,
      },
    }

    vim.api.nvim_create_autocmd("FileType", {
      pattern = "git",
      callback = function(args)
        if not vim.api.nvim_buf_get_name(args.buf):match "^gitlineage://" then
          return
        end

        vim.keymap.set("n", "<CR>", function()
          local sha = vim.api.nvim_get_current_line():match "^commit (%x+)"
          if not sha then
            vim.notify("gitlineage: not on a commit line", vim.log.levels.WARN)
            return
          end
          vim.cmd("DiffBanditGitCommit " .. sha)
        end, { buffer = args.buf, silent = true, desc = "Open commit diff (diffbandit)" })
      end,
    })
  end,
}
