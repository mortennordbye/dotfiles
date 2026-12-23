-- Claude in a real Ghostty split next to nvim, instead of in a terminal
-- buffer inside it. Claude Code then talks to Ghostty itself, which it needs
-- to show images; nvim's terminal drops them.
--
--   ┌──────┬─────────────────────┐
--   │ nvim │ Claude              │   nvim keeps the activity bar, the tree
--   │ tree │                     │   and the code; it opens, sizes, hides
--   │ code ├─────────────────────┤   and closes the two splits on the right
--   │      │ shell (<A-t>)       │
--   └──────┴─────────────────────┘
--
-- This is a terminal provider for claudecode.nvim (lua/plugins/claudecode.lua),
-- so its commands and keys work unchanged, and diffs still open in nvim. Where
-- Ghostty can't be scripted (Linux, SSH, another terminal) is_available() is
-- false and the panel inside nvim is used.
--
-- Two limits of Ghostty shape this file:
--   * It can't hide one split, only zoom one over all others. Hiding Claude
--     zooms nvim. The shell can't be hidden next to a visible Claude, so an
--     idle one is closed, and one with a running command shrinks to a strip.
--   * It resizes by points and does not tell its cell size, so fit() measures
--     the result and corrects itself.

local ghostty = require("config.ghostty")

local M = {}

---@class claude_split.Term
---@field id string
---@field tty string

local claude ---@type claude_split.Term?
local shell ---@type claude_split.Term?
local shell_small = false -- the shell is the strip
local hidden = false -- nvim is zoomed over the splits
local cols_shown = 0 -- nvim's width before that
local opening = false

-- Claude's share of the width while the code shows, and while a diff does.
local SHARE, DIFF_SHARE = 0.6, 0.4
-- The shell's share of the height.
local SHELL_SHARE = 0.35

M.diff = false

local function refresh()
  local bar = package.loaded["config.activitybar"]
  if bar and bar.refresh then
    bar.refresh()
  end
end

---@return boolean
function M.running()
  return claude ~= nil
end

---@return boolean
function M.visible()
  return claude ~= nil and not hidden
end

---@return boolean
function M.shell_visible()
  return M.visible() and shell ~= nil and not shell_small
end

-- Processes of the Claude split (lua/config/claude_account.lua).
---@return integer[]
function M.pids()
  return claude and ghostty.pids(claude.tty) or {}
end

-- Sizing ---------------------------------------------------------------------

-- Points per cell. First guesses; fit() replaces them with measured values.
local points = { cols = 8.3, rows = 19 }
local generation = { cols = 0, rows = 0 }

-- Move a divider until `measure()` is `target` cells.
---@param axis "cols"|"rows"
---@param id string the terminal to resize
---@param measure fun(): integer?
---@param target integer
---@param grow string direction that adds cells
---@param shrink string
---@param done? fun()
local function fit(axis, id, measure, target, grow, shrink, done)
  generation[axis] = generation[axis] + 1
  local mine, tries = generation[axis], 0
  local function round()
    local now = measure()
    if mine ~= generation[axis] then
      return
    end
    if not now or now == target or tries >= 4 then
      return done and done()
    end
    tries = tries + 1
    local amount = math.max(1, math.floor(math.abs(target - now) * points[axis] + 0.5))
    ghostty.act(id, ("resize_split:%s,%d"):format(target > now and grow or shrink, amount), function(ok)
      if not ok then
        return done and done()
      end
      vim.defer_fn(function()
        local after = measure()
        -- learn from moves long enough to measure, unless Ghostty stopped at
        -- its smallest size
        if after and math.abs(after - now) >= 8 then
          local measured = amount / math.abs(after - now)
          if measured > points[axis] / 2 and measured < points[axis] * 2 then
            points[axis] = measured
          end
        end
        round()
      end, 60)
    end)
  end
  round()
end

-- The width a window should keep, nil for a code window. The tree's comes from
-- its settings: its width now may be what a narrow nvim left it.
---@param w integer
---@return integer?
local function fixed_width(w)
  if vim.api.nvim_win_get_config(w).relative ~= "" then
    return
  end
  if vim.bo[vim.api.nvim_win_get_buf(w)].filetype == "snacks_layout_box" then
    return vim.tbl_get(Snacks.config.picker, "sources", "explorer", "layout", "layout", "width") or 40
  end
  return vim.wo[w].winfixwidth and vim.api.nvim_win_get_width(w) or nil
end

-- The columns nvim needs in Claude Focus: everything but the code windows.
local function sidebar_cols()
  local total = 0
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local width = fixed_width(w)
    total = total + (width and width + 1 or 0)
  end
  return math.max(total, 12)
end

-- After nvim changed width: the tree back to its own.
local function restore_widths()
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local width = fixed_width(w)
    if width and vim.api.nvim_win_get_width(w) ~= width then
      pcall(vim.api.nvim_win_set_width, w, width)
    end
  end
  require("config.layout").leave_squeezed()
end

local fitting = false

-- Give nvim the width the current mode calls for.
---@param done? fun()
function M.fit(done)
  if not M.visible() then
    return done and done()
  end
  ---@cast claude claude_split.Term
  local size = ghostty.size(claude.tty)
  if not size then
    return done and done()
  end
  local total = vim.o.columns + size.cols
  local target
  if M.diff then
    target = math.floor(total * (1 - DIFF_SHARE))
  elseif require("config.layout").focus then
    target = sidebar_cols()
  else
    target = math.floor(total * (1 - SHARE))
  end
  fitting = true
  ghostty.me(function(id)
    if not id then
      fitting = false
      return
    end
    fit(
      "cols",
      id,
      function()
        return vim.o.columns
      end,
      target,
      "right",
      "left",
      function()
        fitting = false
        restore_widths()
        if done then
          done()
        end
      end
    )
  end)
end

---@param share number of the height right of nvim
---@param done? fun()
local function fit_shell(share, done)
  if not (claude and shell) then
    return
  end
  local tty = shell.tty
  local size = ghostty.size(tty)
  fit("rows", claude.id, function()
    local s = ghostty.size(tty)
    return s and s.rows
  end, share == 0 and 1 or math.floor(vim.o.lines * share), "up", "down", done)
  return size
end

-- State ----------------------------------------------------------------------

-- A command runs in the shell, in front or in the background.
---@param t claude_split.Term
local function shell_busy(t)
  return #ghostty.pids(t.tty) > 1
end

-- Claude is gone: its split closed.
local function forget()
  claude, hidden, opening = nil, false, false
  if shell then
    -- without Claude the shell would sit alone next to nvim; one with a
    -- running command stays, as a split of your own
    if not shell_busy(shell) then
      ghostty.run({ "close", shell.id })
    end
    shell, shell_small = nil, false
  end
  M.diff = false
  require("config.layout").claude_gone()
end

-- Drop splits that closed by themselves. Runs when nvim is resized or
-- focused, which is what happens when a neighbour goes away.
---@param done? fun()
local function sync(done)
  if not (claude or shell) then
    return done and done()
  end
  ghostty.list(function(ids)
    if ids then
      if shell and not ids[shell.id] then
        shell, shell_small = nil, false
        refresh()
      end
      if claude and not ids[claude.id] then
        forget()
      elseif claude and not ghostty.size(claude.tty) then
        -- the program ended but its split is still there
        ghostty.run({ "close", claude.id })
        forget()
      end
    end
    if done then
      done()
    end
  end)
end

---@param s string
local function quote(s)
  return "'" .. s:gsub("'", "'\\''") .. "'"
end

-- Focus the split on the right. Leaves zoom, so it also shows a hidden Claude.
function M.focus_claude()
  if not claude then
    return
  end
  ghostty.me(function(id)
    if id then
      -- leaving the zoom resizes nvim; measure after that
      local wait = hidden and 200 or 0
      hidden = false
      ghostty.act(id, "goto_split:right", function()
        vim.defer_fn(M.fit, wait)
        refresh()
      end)
    end
  end)
end

function M.focus_nvim()
  if M.visible() then
    ---@cast claude claude_split.Term
    ghostty.act(claude.id, "goto_split:left")
  end
end

local function hide()
  ghostty.me(function(id)
    if id and claude and not hidden then
      hidden, cols_shown = true, vim.o.columns
      ghostty.act(id, "toggle_split_zoom", refresh)
    end
  end)
end

-- Provider -------------------------------------------------------------------

function M.setup() end

function M.is_available()
  return ghostty.available()
end

function M.get_active_bufnr()
  return nil
end

---@param cmd string
---@param env table<string, string>
---@param config? table
---@param focus? boolean false: leave the focus in nvim
function M.open(cmd, env, config, focus)
  if claude then
    if focus ~= false or hidden then
      M.focus_claude()
    end
    return
  end
  if opening then
    return
  end
  opening = true
  ghostty.me(function(id)
    if not id then
      opening = false
      vim.notify("Ghostty did not answer; Claude can't open in a split", vim.log.levels.ERROR)
      return
    end
    local vars = { "PATH=" .. vim.env.PATH }
    for k, v in pairs(env or {}) do
      vars[#vars + 1] = k .. "=" .. v
    end
    -- Keep the split open when Claude fails to start, so the error can be
    -- read. Then have nvim close it: Ghostty keeps the split of a finished
    -- command ("press any key").
    local script = ('%s; c=$?; if [ $c -gt 0 ] && [ $c -lt 128 ]; then echo "Exit code $c. Press Enter."; read c; fi; %s --server %s --remote-expr %s >/dev/null 2>&1'):format(
      cmd,
      quote(vim.v.progpath),
      quote(vim.v.servername),
      quote("v:lua.require'config.claude_split'.ended()")
    )
    ghostty.run({
      "split",
      id,
      "right",
      vim.json.encode({
        cwd = config and config.cwd or vim.fn.getcwd(),
        command = "/bin/sh -c " .. quote(script),
        env = vars,
      }),
    }, function(ok, new)
      if not ok then
        opening = false
        vim.notify("Claude split: " .. new, vim.log.levels.ERROR)
        return
      end
      ghostty.list(function(ids)
        opening = false
        if not (ids and ids[new]) then
          return
        end
        claude, hidden = { id = new, tty = ids[new] }, false
        refresh()
        M.fit()
        if focus == false then
          M.focus_nvim()
        end
      end)
    end)
  end)
end

-- Claude ended by itself; its launch line in open() calls this.
function M.ended()
  vim.schedule(function()
    if claude then
      ghostty.run({ "close", claude.id })
      forget()
    end
  end)
  return ""
end

-- Close Claude's split. done runs once its processes have ended, so a new
-- Claude can resume the same chat.
---@param done? fun()
function M.close(done)
  if not claude then
    return done and done()
  end
  local id, pids, tries = claude.id, M.pids(), 0
  local function wait()
    local alive = vim.tbl_filter(function(pid)
      return vim.uv.kill(pid, 0) == 0
    end, pids)
    if #alive == 0 or tries >= 50 then
      return done and done()
    end
    tries = tries + 1
    if tries == 20 then
      for _, pid in ipairs(alive) do
        vim.uv.kill(pid, "sigterm")
      end
    end
    vim.defer_fn(wait, 100)
  end
  ghostty.run({ "close", id }, function()
    if claude and claude.id == id then
      forget()
    end
    wait()
  end)
end

function M.simple_toggle(cmd, env, config)
  sync(function()
    if M.visible() then
      hide()
    else
      M.open(cmd, env, config)
    end
  end)
end

-- Called from nvim, so Claude never has the focus here: go to it.
function M.focus_toggle(cmd, env, config)
  sync(function()
    M.open(cmd, env, config)
  end)
end

M.toggle = M.simple_toggle

-- Shell ----------------------------------------------------------------------

-- Show or hide the shell under Claude.
---@param cwd string
function M.toggle_shell(cwd)
  sync(function()
    if not M.visible() then
      return
    end
    ---@cast claude claude_split.Term
    if shell and shell_small then
      shell_small = false
      fit_shell(SHELL_SHARE)
      ghostty.act(claude.id, "goto_split:down", refresh)
    elseif shell then
      if shell_busy(shell) then
        shell_small = true
        fit_shell(0)
        ghostty.act(shell.id, "goto_split:up", refresh)
      else
        ghostty.run({ "close", shell.id }, function()
          shell = nil
          refresh()
        end)
      end
    else
      ghostty.run({ "split", claude.id, "down", vim.json.encode({ cwd = cwd }) }, function(ok, new)
        if not ok then
          return vim.notify("Shell split: " .. new, vim.log.levels.ERROR)
        end
        ghostty.list(function(ids)
          if ids and ids[new] then
            shell, shell_small = { id = new, tty = ids[new] }, false
            fit_shell(SHELL_SHARE)
            refresh()
          end
        end)
      end)
    end
  end)
end

-- Events ---------------------------------------------------------------------

do
  local group = vim.api.nvim_create_augroup("claude_split", { clear = true })
  local timer = assert(vim.uv.new_timer())

  vim.api.nvim_create_autocmd({ "VimResized", "FocusGained" }, {
    group = group,
    callback = function(ev)
      if not claude or fitting then
        return
      end
      timer:start(250, 0, function()
        vim.schedule(function()
          sync(function()
            if not claude or fitting then
              return
            end
            if hidden and ev.event == "VimResized" then
              -- a Ghostty key (goto_split) left the zoom on its own
              if vim.o.columns <= cols_shown then
                hidden = false
                refresh()
              end
            elseif not hidden and require("config.layout").focus and not M.diff then
              M.fit() -- the window changed size, or the divider was dragged
            end
          end)
        end)
      end)
    end,
  })

  -- The tree opened or closed: in Claude Focus nvim is as wide as the tree.
  vim.api.nvim_create_autocmd({ "WinClosed", "WinNew" }, {
    group = group,
    callback = function()
      vim.defer_fn(function()
        if M.visible() and not fitting and not M.diff and require("config.layout").focus then
          M.fit()
        end
      end, 150)
    end,
  })

  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      for _, t in pairs({ claude or false, shell or false }) do
        if t then
          ghostty.detach({ "close", t.id })
        end
      end
    end,
  })
end

return M
