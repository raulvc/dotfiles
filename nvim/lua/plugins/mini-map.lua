return {
  "echasnovski/mini.map",
  lazy = false,
  config = function()
    local map = require "mini.map"

    -- Paint DiffBandit panes: each session's view.line_meta knows which side
    -- rows are add/change/delete (context is skipped). Covers regular diffs,
    -- merge 3-way panes and folder diffs; the merge result buffer is shared
    -- by two pairs, so it unions both. No-op on normal buffers.
    map.gen_integration.diffbandit = function(hl_groups)
      hl_groups = vim.tbl_extend("force", {
        add = "DiffBanditAdd",
        change = "DiffBanditChangeRight",
        delete = "DiffBanditDelete",
      }, hl_groups or {})

      return function()
        local ok, entries = pcall(function()
          local source = (map.current.buf_data or {}).source
          if not source or not vim.api.nvim_buf_is_valid(source) then
            return {}
          end
          local has_state, state = pcall(require, "diffbandit.state")
          if not has_state then
            return {}
          end

          local found = {}
          local function collect(meta_list, index_key)
            for _, meta in ipairs(meta_list or {}) do
              if meta[index_key] and (meta.kind == "add" or meta.kind == "delete" or meta.kind == "change") then
                found[#found + 1] = { line = meta[index_key], hl_group = hl_groups[meta.kind] }
              end
            end
          end

          for _, session in pairs(state.sessions or {}) do
            if session and not session.disposed then
              if source == session.left_buf then
                collect(session.view and session.view.line_meta, "left_index")
              elseif source == session.right_buf then
                collect(session.view and session.view.line_meta, "right_index")
              elseif source == session.local_buf then
                collect(session.local_result_pair and session.local_result_pair.view.line_meta, "left_index")
              elseif source == session.remote_buf then
                collect(session.result_remote_pair and session.result_remote_pair.view.line_meta, "right_index")
              elseif source == session.result_buf then
                collect(session.local_result_pair and session.local_result_pair.view.line_meta, "right_index")
                collect(session.result_remote_pair and session.result_remote_pair.view.line_meta, "left_index")
              end
            end
          end
          return found
        end)
        return ok and entries or {}
      end
    end

    map.setup {
      integrations = {
        map.gen_integration.diffbandit(),
        map.gen_integration.gitsigns {
          add = "GitSignsAdd",
          change = "GitSignsChange",
          delete = "GitSignsDelete",
        },
        map.gen_integration.diagnostic {
          error = "DiagnosticFloatingError",
          warn = "DiagnosticFloatingWarn",
          info = "DiagnosticFloatingInfo",
          hint = "DiagnosticFloatingHint",
        },
      },
      symbols = {
        encode = map.gen_encode_symbols.block "3x2",
        scroll_line = "█",
        scroll_view = "┃",
      },
      window = {
        side = "right",
        width = 10,
        winblend = 55,
        show_integration_count = true,
        focusable = true,
        zindex = 1,
      },
    }

    -- Smart auto-open logic
    local function in_diffbandit_pane()
      if not package.loaded["diffbandit"] then
        return false
      end
      local ok, res = pcall(function()
        local state = require "diffbandit.state"
        local view = state.sessions[vim.api.nvim_get_current_tabpage()]
        if not view or view.disposed then
          return false
        end
        local win = vim.api.nvim_get_current_win()
        return win == view.left_win or win == view.right_win
            or win == view.local_win or win == view.result_win or win == view.remote_win
      end)
      return ok and res or false
    end

    local function owned_by_diffbandit()
      if not package.loaded["diffbandit"] then
        return false
      end
      local ok, owned = pcall(require("diffbandit").owns_buffer, vim.api.nvim_get_current_buf())
      return ok and owned or false
    end

    local function map_action()
      if in_diffbandit_pane() then
        return "open"
      end
      if owned_by_diffbandit() then
        return "keep"
      end

      local bt = vim.bo.buftype
      local ft = vim.bo.filetype
      local excluded_ft = {
        "help",
        "alpha",
        "dashboard",
        "neo-tree",
        "Trouble",
        "trouble",
        "lazy",
        "mason",
        "notify",
        "toggleterm",
        "lazyterm",
        "NvimTree",
        "codecompanion",
        "TelescopePrompt",
        "terminal",
        "minimap",
        "neotest-output-panel",
        "neotest-summary",
        "neotest-attach",
      }

      if bt ~= "" or vim.tbl_contains(excluded_ft, ft) or vim.fn.expand "%" == "" then
        return "close"
      end
      return "open"
    end

    vim.api.nvim_create_autocmd({ "BufEnter", "WinEnter" }, {
      callback = function()
        local action = map_action()
        if action == "open" then
          map.open()
        elseif action == "close" then
          map.close()
        end
      end,
    })

    -- Keybindings
    vim.keymap.set("n", "<leader>mm", map.toggle, { desc = "Toggle minimap" })
    vim.keymap.set("n", "<leader>mr", map.refresh, { desc = "Refresh minimap" })
    vim.keymap.set("n", "<leader>mf", map.toggle_focus, { desc = "Focus minimap" })
  end,
}
