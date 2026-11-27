local function get_default_branch()
  local result = vim.fn.system "git symbolic-ref refs/remotes/origin/HEAD 2>/dev/null"

  if vim.v.shell_error ~= 0 then
    return "main" -- fallback to main if command fails
  end

  result = result:gsub("^refs/remotes/origin/", ""):gsub("%s+$", "")

  if result ~= "master" and result ~= "main" then
    vim.notify("Default branch detected as: " .. result, vim.log.levels.WARN)
  end

  if result == "" then
    return "main" -- fallback to main if empty result
  end

  return result
end

local function capture_cursor_origin()
  local line = vim.api.nvim_win_get_cursor(0)[1]
  local text = vim.api.nvim_buf_get_lines(0, line - 1, line, false)[1]
  if text then
    return { line = line, text = text }
  end
  return { line = line }
end

local function capture_pane_origin(session, side)
  local src_win = side == "left" and session.left_win or session.right_win
  if not (src_win and vim.api.nvim_win_is_valid(src_win)) then
    return nil
  end
  local lines = side == "left" and (session.view and session.view.left)
    or (session.view and session.view.right) or {}
  local line = vim.api.nvim_win_get_cursor(src_win)[1]
  return { line = line, text = lines[line], side = side }
end

-- Land a (possibly freshly replaced) session's pane on `origin`: same line,
-- or the nearest row carrying the same text when the version shifted lines.
local function land_on_pane(session, origin)
  if not origin then
    return
  end
  -- Defer past diffbandit's own scheduled focus handling on open (closing the
  -- commit panel crosses an aux window, which schedules a refocus), so the
  -- landing pane and line win.
  vim.schedule(function()
    pcall(function()
      local src_win = origin.side == "left" and session.left_win or session.right_win
      if not (src_win and vim.api.nvim_win_is_valid(src_win)) then
        return
      end
      -- View rows are the pane's real content; the buffer itself carries
      -- extra empty padding rows past the end of the file.
      local lines = origin.side == "left" and (session.view and session.view.left)
        or (session.view and session.view.right) or {}
      if #lines == 0 then
        return
      end
      local target = math.min(origin.line, #lines)
      -- Uncommitted edits above the cursor can shift the line; prefer
      -- re-finding the hovered text near its original position.
      if origin.text and lines[target] ~= origin.text then
        local max_radius = math.max(target - 1, #lines - target)
        for radius = 1, max_radius do
          local above, below = target - radius, target + radius
          if above >= 1 and lines[above] == origin.text then
            target = above
            break
          end
          if below <= #lines and lines[below] == origin.text then
            target = below
            break
          end
        end
      end
      vim.api.nvim_set_current_win(src_win)
      vim.api.nvim_win_set_cursor(src_win, { target, 0 })
      session:snap_to_cursor()
    end)
  end)
end

local function land_on_origin_line(session, origin)
  if origin then
    origin.side = origin.side or "right"
  end
  land_on_pane(session, origin)
end

local function line_history_commits(root, relpath, from, to)
  local result = vim.fn.system {
    "git",
    "-C",
    root,
    "log",
    "-L",
    ("%d,%d:%s"):format(from, to, relpath),
    "--format=%H",
  }
  if vim.v.shell_error ~= 0 then
    return nil
  end
  local commits = {}
  for line in result:gmatch "[^\r\n]+" do
    local hash = line:match "^([%x]+)$"
    if hash and #hash == 40 and hash ~= commits[#commits] then
      commits[#commits + 1] = { hash = hash }
    end
  end
  if #commits == 0 then
    return nil
  end
  return commits
end

local function git_file_history(range)
  local path = vim.api.nvim_buf_get_name(0)
  local diffbandit = require "diffbandit"
  local pathspecs = {}
  local origin = capture_cursor_origin()

  if path ~= "" then
    local root = vim.fs.root(path, ".git")
    if root and path:sub(1, #root + 1) == root .. "/" then
      pathspecs = { path:sub(#root + 2) }
      local commits = require("diffbandit.git").log(root, { pathspecs = pathspecs })
      if commits and commits[1] then
        -- Keep the review scoped to this file: pathspecs filter the commit's
        -- file queue and preferred_path opens this file even when the commit
        -- touched others (otherwise the queue opens its first entry).
        -- From visual mode, git log -L narrows the commit walk to commits
        -- that touched the selected line range; falling back to file scope
        -- when the range lookup yields nothing.
        local walk_commits = commits
        if range and range[1] and range[2] then
          local lo, hi = math.min(range[1], range[2]), math.max(range[1], range[2])
          walk_commits = line_history_commits(root, pathspecs[1], lo, hi) or commits
        end
        local session, err = diffbandit.git_commit(walk_commits[1].hash, {
          root = root,
          pathspecs = pathspecs,
          preferred_path = { path = pathspecs[1] },
          log_walk = {
            commits = walk_commits,
            index = 1,
            opts = { pathspecs = pathspecs, root = root },
          },
        })
        if session then
          if session.toggle_commit_panel then
            pcall(function()
              session:toggle_commit_panel()
            end)
          end
          land_on_origin_line(session, origin)
          return
        end
        if err then
          vim.notify(tostring(err), vim.log.levels.ERROR)
          return
        end
      elseif commits then
        vim.notify("No commits found for this file", vim.log.levels.INFO)
        return
      end
    end
  end

  local ok, err = diffbandit.git_log { pathspecs = pathspecs }
  if not ok and err then
    vim.notify(tostring(err), vim.log.levels.ERROR)
  end
end

local function active_view()
  local ok, view = pcall(function()
    local state = require "diffbandit.state"
    local view = state.sessions[vim.api.nvim_get_current_tabpage()]
    if view and not view.disposed then
      return view
    end
  end)
  if ok then
    return view
  end
  return nil
end

local function session_panes(view)
  local panes
  if view.left_win and view.right_win then
    panes = { view.left_win, view.right_win }
  elseif view.local_win and view.result_win and view.remote_win then
    panes = { view.local_win, view.result_win, view.remote_win }
  end
  if not panes then
    return nil
  end
  local panel = view.panel
  if panel and panel.visible and panel.nav_win and vim.api.nvim_win_is_valid(panel.nav_win) then
    table.insert(panes, 1, panel.nav_win)
  end
  return panes
end

local function focus_pane(target)
  if not (target and vim.api.nvim_win_is_valid(target)) then
    return
  end
  local offset = vim.fn.winline() + vim.api.nvim_win_get_position(0)[1]
  vim.api.nvim_set_current_win(target)
  local row = offset - vim.api.nvim_win_get_position(target)[1]
  if row >= 1 then
    pcall(vim.cmd, "normal! " .. row .. "H")
  end
end

local nav_installed = {}

local function nav_move(direction)
  local view = active_view()
  if view then
    local panes = session_panes(view)
    local current = vim.api.nvim_get_current_win()
    if panes then
      for i, win in ipairs(panes) do
        if win == current then
          local target
          if direction == "right" then
            target = panes[i + 1]
          else
            target = panes[i - 1]
          end
          if target then
            focus_pane(target)
          end
          return
        end
      end
    end
  end
  local buf = vim.api.nvim_get_current_buf()
  nav_installed[buf] = nil
  pcall(vim.keymap.del, "n", "<M-Right>", { buffer = buf })
  pcall(vim.keymap.del, "n", "<M-Left>", { buffer = buf })
  require("smart-splits").move_cursor(direction)
end

local function install_session_maps(view)
  local panes = session_panes(view)
  if not panes then
    return
  end
  for _, win in ipairs(panes) do
    if vim.api.nvim_win_is_valid(win) then
      local buf = vim.api.nvim_win_get_buf(win)
      if not nav_installed[buf] then
        nav_installed[buf] = true
        vim.keymap.set("n", "<M-Right>", function()
          nav_move "right"
        end, { buffer = buf, desc = "Move to right diff pane" })
        vim.keymap.set("n", "<M-Left>", function()
          nav_move "left"
        end, { buffer = buf, desc = "Move to left diff pane" })
      end
    end
  end
end

local function install_nav_maps()
  local buf = vim.api.nvim_get_current_buf()
  local view = active_view()
  if not view then
    if nav_installed[buf] then
      nav_installed[buf] = nil
      pcall(vim.keymap.del, "n", "<M-Right>", { buffer = buf })
      pcall(vim.keymap.del, "n", "<M-Left>", { buffer = buf })
    end
    return
  end
  install_session_maps(view)
end

local minimap_ticks = {}

local function sync_minimap()
  if not package.loaded["mini.map"] then
    return
  end
  pcall(function()
    local map = require "mini.map"
    local mapwin = map.current.win_data and map.current.win_data[vim.api.nvim_get_current_tabpage()]
    if not (mapwin and vim.api.nvim_win_is_valid(mapwin)) then
      return
    end
    local source = (map.current.buf_data or {}).source
    if source == vim.api.nvim_get_current_buf() then
      -- DiffBandit reuses its pane buffers across files, so re-encode the map
      -- (lines + integrations) only when the tracked text actually changed.
      local tick = vim.api.nvim_buf_get_changedtick(source)
      if minimap_ticks[source] ~= tick then
        minimap_ticks[source] = tick
        map.refresh({}, { scrollbar = false })
      else
        map.refresh({}, { integrations = false, lines = false })
      end
    else
      map.refresh({})
    end
  end)
end

-- Blame bar: a sidebar split left of the left pane showing, per line, the
-- author and date of the commit that last touched it (the left side's base
-- revision). Rendered async via git blame --porcelain; rows align 1:1 with
-- the left pane buffer and the viewport follows the pane's topline.
local BLAME_AUTHOR_WIDTH = 8
local blame_bars = setmetatable({}, { __mode = "k" })

local function blame_close(session)
  local bar = blame_bars[session]
  if not bar then
    return
  end
  blame_bars[session] = nil
  if bar.win and vim.api.nvim_win_is_valid(bar.win) then
    pcall(vim.api.nvim_win_close, bar.win, true)
  end
  if bar.buf and vim.api.nvim_buf_is_valid(bar.buf) then
    pcall(vim.api.nvim_buf_delete, bar.buf, { force = true })
  end
end

local function blame_sync_topline(bar)
  if not (bar.win and vim.api.nvim_win_is_valid(bar.win) and bar.source_win
      and vim.api.nvim_win_is_valid(bar.source_win)) then
    return
  end
  pcall(function()
    local info = vim.fn.getwininfo(bar.source_win)[1]
    if info and info.topline >= 1 then
      vim.api.nvim_win_call(bar.win, function()
        vim.fn.winrestview { topline = info.topline, lnum = info.topline }
      end)
    end
  end)
end

local function blame_parse_porcelain(output)
  local meta = {}
  local rows = {}
  local cur_hash, cur_final
  for line in output:gmatch "[^\r\n]+" do
    local hash, final = line:match("^(%x+) (%d+) (%d+)")
    if hash then
      cur_hash, cur_final = hash, tonumber(final)
    elseif cur_hash then
      local author = line:match "^author (.+)$"
      if author then
        local m = meta[cur_hash] or {}
        meta[cur_hash] = m
        m.author = author
      else
        local time = line:match "^author%-time (%d+)"
        if time then
          local m = meta[cur_hash] or {}
          meta[cur_hash] = m
          m.time = tonumber(time)
        elseif line:match "^\t" then
          local m = meta[cur_hash]
          if m and m.author then
            rows[cur_final] = m
          end
          cur_hash, cur_final = nil, nil
        end
      end
    end
  end
  return rows
end

local function blame_render(session)
  local bar = blame_bars[session]
  if not bar then
    return
  end
  local queue = session.file_queue
  local source = session.left
  local left_lines = session.view and session.view.left
  local root = queue and queue.root
  local path = source and source.path
  if not (root and path and left_lines and #left_lines > 0 and vim.api.nvim_buf_is_valid(bar.buf)) then
    return
  end
  local base = (queue.opts and queue.opts.base) or "HEAD"
  vim.system({ "git", "-C", root, "blame", "--porcelain", base, "--", path }, { text = true }, function(result)
    vim.schedule(function()
      if session.disposed or blame_bars[session] ~= bar then
        return
      end
      if result.code ~= 0 then
        blame_close(session)
        return
      end
      local rows = blame_parse_porcelain(result.stdout or "")
      local lines = {}
      for i = 1, #left_lines do
        local rec = rows[i]
        if rec then
          lines[i] = ("%-"
            .. BLAME_AUTHOR_WIDTH
            .. "." .. BLAME_AUTHOR_WIDTH .. "s %10s"):format(rec.author, os.date("%Y-%m-%d", rec.time or 0))
        else
          lines[i] = ""
        end
      end
      -- Pad to the pane buffer's full height so toplines stay comparable.
      local total = vim.api.nvim_buf_line_count(session.left_buf)
      for i = #left_lines + 1, total do
        lines[i] = ""
      end
      if vim.api.nvim_buf_is_valid(bar.buf) then
        bar.tick = vim.api.nvim_buf_get_changedtick(session.left_buf)
        vim.api.nvim_buf_set_lines(bar.buf, 0, -1, false, lines)
        blame_sync_topline(bar)
        -- DiffBandit settles the pane viewport in a debounced rerender; follow
        -- it once more after that so the bar lands on the final topline.
        vim.defer_fn(function()
          local live = blame_bars[session]
          if live == bar then
            blame_sync_topline(bar)
          end
        end, 40)
      end
    end)
  end)
end

local function blame_open(session)
  if not (session.left_win and vim.api.nvim_win_is_valid(session.left_win)
      and session.left_buf and session.view and session.view.left
      and session.file_queue and session.file_queue.opts
      and session.left and session.left.path) then
    return
  end
  local buf = vim.api.nvim_create_buf(false, true)
  pcall(vim.api.nvim_buf_set_var, buf, "diffbandit_blame_bar", true)
  local ok, win = pcall(vim.api.nvim_open_win, buf, false, {
    split = "left",
    win = session.left_win,
    width = BLAME_AUTHOR_WIDTH + 12,
  })
  if not ok or not win or not vim.api.nvim_win_is_valid(win) then
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
    return
  end
  for opt, value in pairs({
    wrap = false,
    number = false,
    relativenumber = false,
    cursorline = false,
    cursorcolumn = false,
    signcolumn = "no",
    foldcolumn = "0",
    spell = false,
    list = false,
    winfixwidth = true,
  }) do
    pcall(vim.api.nvim_set_option_value, opt, value, { win = win })
  end
  local bar = { win = win, buf = buf, source_win = session.left_win }
  blame_bars[session] = bar
  vim.api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(session.left_win),
    callback = function()
      if not session.disposed then
        blame_close(session)
      end
    end,
  })
  blame_render(session)
end

local function blame_sync(session)
  local bar = blame_bars[session]
  if not bar then
    return
  end
  if session.disposed or not (session.left_win and vim.api.nvim_win_is_valid(session.left_win)) then
    blame_close(session)
    return
  end
  if not vim.api.nvim_win_is_valid(bar.win) then
    blame_bars[session] = nil
    return
  end
  -- DiffBandit reuses pane buffers across files: a changed tick means new
  -- content, so re-run blame; otherwise just follow the pane's viewport.
  local tick = vim.api.nvim_buf_get_changedtick(session.left_buf)
  if bar.tick ~= tick then
    bar.tick = tick
    blame_render(session)
  else
    blame_sync_topline(bar)
    -- Re-follow after DiffBandit's debounced viewport settle (it can move the
    -- pane topline after the WinScrolled event that triggered us).
    vim.defer_fn(function()
      local live = blame_bars[session]
      if live == bar and session.left_win and vim.api.nvim_win_is_valid(session.left_win) then
        blame_sync_topline(bar)
      end
    end, 40)
  end
end

local function setup_integrations()
  local group = vim.api.nvim_create_augroup("DiffBanditIntegrations", { clear = true })

  local following = false
  vim.api.nvim_create_autocmd({ "CursorMoved", "WinScrolled" }, {
    group = group,
    callback = function()
      if following then
        return
      end
      local view = active_view()
      if not view then
        return
      end
      local win = vim.api.nvim_get_current_win()
      if win ~= view.left_win and win ~= view.right_win and win ~= view.local_win
          and win ~= view.result_win and win ~= view.remote_win then
        return
      end
      following = true
      pcall(function()
        view:snap_to_cursor()
      end)
      following = false
      sync_minimap()
      pcall(blame_sync, view)
    end,
  })

  vim.api.nvim_create_autocmd({ "WinEnter", "BufEnter" }, {
    group = group,
    callback = install_nav_maps,
  })

  pcall(function()
    local state = require "diffbandit.state"
    if not state.__nav_register_patched then
      local orig_register = state.register
      state.register = function(session)
        orig_register(session)
        vim.schedule(function()
          if not session.disposed then
            install_session_maps(session)
            pcall(blame_open, session)
          end
        end)
      end
      state.__nav_register_patched = true
    end

    -- gitk-style commit walk: stepping older/newer replaces the session, which
    -- resets the view. Carry the focused pane's line (and its text, so shifts
    -- between versions are re-matched) into the replacement session.
    local diffbandit_mod = require "diffbandit"
    if not diffbandit_mod.__log_step_position_patched then
      local orig_step = diffbandit_mod.git_log_step
      diffbandit_mod.git_log_step = function(session, delta)
        local origin
        pcall(function()
          local win = vim.api.nvim_get_current_win()
          local side = win == session.left_win and "left" or "right"
          origin = capture_pane_origin(session, side)
        end)
        local stepped = orig_step(session, delta)
        if stepped then
          local replacement = state.sessions[vim.api.nvim_get_current_tabpage()]
          if replacement and not replacement.disposed then
            land_on_pane(replacement, origin)
          end
        end
        return stepped
      end
      diffbandit_mod.__log_step_position_patched = true
    end
  end)
end

return {
  {
    -- NOTE: jump between hunks with ]c and [c, between files with ]f and [f;
    -- press g? inside any DiffBandit window for its keys (see :h diffbandit)
    "CoreyKaylor/diffbandit.nvim",
    cmd = {
      "DiffBandit",
      "DiffBanditBuffers",
      "DiffBanditFolderDiff",
      "DiffBanditGit",
      "DiffBanditGitCurrent",
      "DiffBanditCommitPanel",
      "DiffBanditGitMenu",
      "DiffBanditGitLog",
      "DiffBanditGitCommit",
      "DiffBanditGitCompare",
      "DiffBanditGitCheckout",
      "DiffBanditMerge",
      "DiffBanditClose",
    },
    opts = {
      ui = {
        status = {
          icons = "nerd",
        },
      },
      git = {
        panel = {
          width = 55,
          icons = "nerd",
        },
      },
    },
    config = function(_, opts)
      require("diffbandit").setup(opts)
      setup_integrations()
    end,

    keys = {
      {
        "<leader>gdq",
        function()
          pcall(function()
            vim.cmd "DiffBanditClose"
          end)
        end,
        desc = "Close DiffBandit tab",
      },

      {
        "<leader>gdh",
        git_file_history,
        mode = "n",
        desc = "File history",
      },
      {
        "<leader>gdh",
        function()
          -- While visual is active the '< '> marks aren't finalized yet; the
          -- selection start lives on mark "v" and the cursor is the other end.
          if vim.fn.mode():find "^[Vv\x16]" then
            git_file_history { vim.fn.line "v", vim.fn.line "." }
          else
            git_file_history { vim.fn.line "'<", vim.fn.line "'>" }
          end
        end,
        mode = "v",
        desc = "History for selected lines",
      },

      { "<leader>gdH", ":DiffBanditGitLog<CR>", desc = "Repo history" },
      { "<leader>gdm", ":DiffBanditGit<CR>", desc = "Solve merge conflicts" },
      { "<leader>gdo", ":DiffBanditGit --base main<CR>", desc = "Diff working tree against main" },
      { "<leader>gdt", ":DiffBanditGit<CR>", desc = "Diff all changes" },
      {
        "<leader>gdp",
        function()
          local ok, err = require("diffbandit").launch { "compare" }
          if not ok and err then
            vim.notify(tostring(err), vim.log.levels.ERROR)
          end
        end,
        desc = "Review current PR",
      },
      {
        "<leader>gdP",
        function()
          local default_branch = get_default_branch()
          local ok, err = require("diffbandit").git_log { rev = "origin/" .. default_branch .. "...HEAD" }
          if not ok and err then
            vim.notify(tostring(err), vim.log.levels.ERROR)
          end
        end,
        desc = "Review current PR (per commit)",
      },
    },
  },
}
