-- Lock Layout: keep the editor, the side panels and the terminals in their
-- own places, like VSCode's editor area, which never disappears.
--
-- Without it the layout can fall apart in two ways:
--
--   1. Close the last file window (:q, :bd, <C-w>c) and only the explorer and
--      the Claude panel are left. The next file opened from the explorer then
--      has nowhere to go: snacks' picker falls back to any split
--      (snacks/picker/core/main.lua, `wins[1] or non_float`), which is often
--      the Claude terminal, and the file replaces it.
--   2. From terminal normal mode in a panel, <C-o>, :e or a buffer switch
--      loads a file into the panel window itself.
--
-- While locked:
--   * closing the last editor window opens a new one where it was, and the
--     panels keep their size;
--   * terminal panels get 'winfixbuf', so nothing else can be loaded into
--     them, and 'winfixwidth' / 'winfixheight', so opening and closing other
--     splits doesn't squash them;
--   * a terminal shows in one window only: a second window on the same
--     terminal (a stray <C-w>s in the Claude panel, say) is closed as soon as
--     it appears. Otherwise closing the original leaves claudecode tracking a
--     window that is gone, and its next toggle opens yet another copy.
--
-- Toggle with <leader>uP (lua/config/keymaps.lua) or the lock icon in the
-- activity bar. The choice is kept across restarts.

local M = {}

local state_file = vim.fn.stdpath("state") .. "/layout_lock.json"

M.locked = true
do
  local ok, data = pcall(function()
    return vim.json.decode(table.concat(vim.fn.readfile(state_file), "\n"))
  end)
  if ok and type(data) == "table" and type(data.locked) == "boolean" then
    M.locked = data.locked
  end
end

---@param w integer
local function is_float(w)
  return vim.api.nvim_win_get_config(w).relative ~= ""
end

-- A window for editing files: a normal buffer in a normal split.
---@param w integer
local function is_editor(w)
  if not vim.api.nvim_win_is_valid(w) or is_float(w) then
    return false
  end
  local b = vim.api.nvim_win_get_buf(w)
  return vim.bo[b].buftype == "" and vim.bo[b].filetype ~= "activitybar" and not vim.w[w].snacks_layout
end

-- A terminal panel (Claude, Copilot, Antigravity, the shell) in a split.
---@param w integer
local function is_term_panel(w)
  return vim.api.nvim_win_is_valid(w) and not is_float(w) and vim.bo[vim.api.nvim_win_get_buf(w)].buftype == "terminal"
end

-- A side panel is narrower than most of the screen; a bottom one spans it.
---@param w integer
local function is_side(w)
  return vim.api.nvim_win_get_width(w) < vim.o.columns * 0.8
end

---@param w integer
local function pin(w)
  local wo = vim.wo[w]
  wo.winfixbuf = M.locked
  if is_side(w) then
    wo.winfixwidth = M.locked
  else
    wo.winfixheight = M.locked
  end
end

local function pin_all()
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    if is_term_panel(w) then
      pin(w)
    end
  end
end

-- The buffer to show in the recreated editor window: the last file used,
-- other than the one whose window was just closed; an empty one otherwise.
---@param closed integer
local function pick_buf(closed)
  local best, used = nil, -1
  for _, info in ipairs(vim.fn.getbufinfo({ buflisted = 1 })) do
    if info.bufnr ~= closed and vim.bo[info.bufnr].buftype == "" and info.lastused > used then
      best, used = info.bufnr, info.lastused
    end
  end
  return best or vim.api.nvim_create_buf(true, false)
end

-- Where the closing window sits in the layout tree: a neighbour in the same
-- row or column, and the side of it the window was on. Splitting that
-- neighbour puts a new window back in the same frame, whatever else is
-- around it (a bottom terminal under everything, one under the editor only).
---@param tab integer
---@param closing integer
---@return {win: integer, split: string}?
local function slot(tab, closing)
  local function find(node, parent, i)
    if node[1] == "leaf" then
      if node[2] == closing then
        return parent, i
      end
      return
    end
    for j, child in ipairs(node[2]) do
      local p, k = find(child, node, j)
      if p then
        return p, k
      end
    end
  end
  local parent, i = find(vim.fn.winlayout(vim.api.nvim_tabpage_get_number(tab)))
  if not parent then
    return
  end
  local row = parent[1] == "row"
  local prev, next = parent[2][i - 1], parent[2][i + 1]
  -- the nearest window of a neighbour: its first one when it comes after,
  -- its last one when it comes before
  local function edge(node, last)
    while node[1] ~= "leaf" do
      node = node[2][last and #node[2] or 1]
    end
    return node[2]
  end
  -- prefer a neighbour that is a single window; splitting inside a group of
  -- windows would put the editor in that group's frame
  if next and (next[1] == "leaf" or not prev or prev[1] ~= "leaf") then
    return { win = edge(next, false), split = row and "left" or "above" }
  elseif prev then
    return { win = edge(prev, true), split = row and "right" or "below" }
  end
end

---@param tab integer
---@param closed_buf integer
---@param where {win: integer, split: string}?
---@param sizes table<integer, {width: integer, height: integer}>
local function restore(tab, closed_buf, where, sizes)
  if not M.locked or vim.v.exiting ~= vim.NIL or not vim.api.nvim_tabpage_is_valid(tab) then
    return
  end
  local wins = vim.api.nvim_tabpage_list_wins(tab)
  for _, w in ipairs(wins) do
    if is_editor(w) then
      return -- something already put one back
    end
  end
  -- nothing but the activity bar and floats left: nvim is on its way out
  local splits = vim.tbl_filter(function(w)
    return not is_float(w) and vim.bo[vim.api.nvim_win_get_buf(w)].filetype ~= "activitybar"
  end, wins)
  if #splits == 0 then
    return
  end
  if not (where and vim.api.nvim_win_is_valid(where.win) and vim.api.nvim_win_get_tabpage(where.win) == tab) then
    -- the neighbour went too: take the rest of the width, full height
    where = { win = -1, split = "right" }
  end

  local ea = vim.o.equalalways
  vim.o.equalalways = false
  local ok, win = pcall(vim.api.nvim_open_win, pick_buf(closed_buf), true, { split = where.split, win = where.win })
  -- the new split took its room from its neighbours; give them their size back
  for w, size in pairs(sizes) do
    if vim.api.nvim_win_is_valid(w) then
      pcall(vim.api.nvim_win_set_width, w, size.width)
      pcall(vim.api.nvim_win_set_height, w, size.height)
    end
  end
  vim.o.equalalways = ea
  if ok then
    vim.api.nvim_set_current_win(win)
    vim.cmd("stopinsert")
  end
end

-- The window snacks / claudecode track carries vim.w.snacks_win; a stray
-- split of it does not. Keep the tracked one, else the oldest.
---@param a integer
---@param b integer
local function keep_first(a, b)
  local ta, tb = vim.w[a].snacks_win ~= nil, vim.w[b].snacks_win ~= nil
  if ta ~= tb then
    return ta
  end
  return a < b
end

local function dedupe()
  if not M.locked then
    return
  end
  local by_buf = {} ---@type table<integer, integer[]>
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if is_term_panel(w) then
      local b = vim.api.nvim_win_get_buf(w)
      by_buf[b] = by_buf[b] or {}
      table.insert(by_buf[b], w)
    end
  end
  for _, wins in pairs(by_buf) do
    if #wins > 1 then
      table.sort(wins, keep_first)
      for i = 2, #wins do
        pcall(vim.api.nvim_win_close, wins[i], true)
      end
    end
  end
end

-- Claude Focus: the Claude panel gets all the width right of the explorer and
-- the code window is hidden, because most of the work is reading Claude, not
-- the code. `nvim .` starts in it (lua/plugins/claudecode.lua).
--
--   * <leader>az or the activity bar icon turns it on and off;
--   * opening a file (explorer, a picker, Claude itself, a :split) turns it
--     off: the file needs a window;
--   * a Claude diff shows the code while it is open, and hides it again after.
--
-- While it is on, closing the code window does not put a new one back (see
-- the WinClosed autocmd). When Claude itself closes, a code window comes back
-- so the screen is not left empty.

M.focus = false

-- A Claude diff has the code window open; the mode stays on meanwhile.
local diffing = false

-- Claude's share of the width while the code shows; the same as
-- split_width_percentage in lua/plugins/claudecode.lua.
local CLAUDE_SHARE = 0.6

---@param w integer
local function is_claude(w)
  if not is_term_panel(w) then
    return false
  end
  local t = vim.b[vim.api.nvim_win_get_buf(w)].snacks_terminal
  local cmd = t and (type(t.cmd) == "table" and table.concat(t.cmd, " ") or t.cmd)
  return cmd ~= nil and cmd:find("claude") ~= nil
end

local function claude_win()
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if is_claude(w) then
      return w
    end
  end
end

local function editors()
  return vim.tbl_filter(is_editor, vim.api.nvim_tabpage_list_wins(0))
end

local function refresh_bar()
  local bar = package.loaded["config.activitybar"]
  if bar and bar.refresh then
    bar.refresh()
  end
end

-- Run fn with the other splits' widths kept, so only Claude takes or gives
-- the room.
---@param claude integer
---@param fn fun()
local function keep_others(claude, fn)
  local sizes = {}
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if w ~= claude and not is_float(w) and not is_editor(w) then
      sizes[w] = vim.api.nvim_win_get_width(w)
    end
  end
  local ea = vim.o.equalalways
  vim.o.equalalways = false
  vim.wo[claude].winfixwidth = false
  fn()
  for w, width in pairs(sizes) do
    if vim.api.nvim_win_is_valid(w) then
      pcall(vim.api.nvim_win_set_width, w, width)
    end
  end
  -- pin first: switching 'equalalways' back on evens out every split that
  -- has no fixed width, and Claude would lose its share
  if vim.api.nvim_win_is_valid(claude) then
    pin(claude)
  end
  vim.o.equalalways = ea
end

local function hide_code()
  local claude = claude_win()
  if not claude then
    return
  end
  keep_others(claude, function()
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      -- the start screen too: `nvim .` shows it where the code would be
      if is_editor(w) or (not is_float(w) and vim.bo[vim.api.nvim_win_get_buf(w)].filetype == "snacks_dashboard") then
        pcall(vim.api.nvim_win_close, w, false)
      end
    end
  end)
end

-- Put a code window back left of Claude; returns it.
---@return integer?
local function show_code()
  local existing = editors()[1]
  if existing then
    return existing
  end
  local claude = claude_win()
  if not claude then
    return
  end
  local win
  keep_others(claude, function()
    win = vim.api.nvim_open_win(pick_buf(-1), false, { split = "left", win = claude })
    pcall(vim.api.nvim_win_set_width, claude, math.floor(vim.o.columns * CLAUDE_SHARE))
  end)
  return win
end

---@param on boolean
function M.set_focus(on)
  if on and not claude_win() then
    require("lazy").load({ plugins = { "claudecode.nvim" } })
    vim.cmd("ClaudeCode")
  end
  M.focus = on
  if on then
    hide_code()
    local claude = claude_win()
    if claude then
      vim.api.nvim_set_current_win(claude)
      vim.cmd("startinsert")
    end
  else
    local win = show_code()
    if win then
      vim.api.nvim_set_current_win(win)
    end
  end
  refresh_bar()
end

function M.toggle_focus()
  -- go by what is on screen too: another tab can have turned the mode off
  local hidden = claude_win() ~= nil and #editors() == 0
  M.set_focus(not (M.focus or hidden))
end

-- A file is about to open: leave focus mode, so it gets a code window
-- (lua/plugins/claudecode.lua). Returns that window.
---@return integer?
function M.before_open()
  if not M.focus then
    return
  end
  M.focus = false
  local win = show_code()
  refresh_bar()
  return win
end

-- The same for a picker, which also has to be pointed at the new window
-- instead of at Claude (lua/plugins/explorer.lua).
---@param picker snacks.Picker
function M.before_jump(picker)
  picker.main = M.before_open() or picker.main
end

-- Code showed up next to Claude some other way (a :split, say): the mode is
-- over, or the next toggle would seem to do nothing.
local function sync_focus()
  if M.focus and not diffing and claude_win() and #editors() > 0 then
    M.focus = false
    refresh_bar()
  end
end

-- A Claude diff is about to open: give it a code window to open in
-- (lua/plugins/claudecode.lua). The mode stays on.
function M.before_diff()
  if M.focus then
    diffing = true
    show_code()
  end
end

-- A Claude diff closed: hide the code again once no diff is left.
function M.after_diff()
  local ok, diff = pcall(require, "claudecode.diff")
  if ok and next(diff._get_active_diffs() or {}) ~= nil then
    return
  end
  if M.focus then
    hide_code()
  end
  diffing = false
end

function M.set(locked)
  M.locked = locked
  pcall(vim.fn.writefile, { vim.json.encode({ locked = locked }) }, state_file)
  pin_all()
  refresh_bar()
end

function M.toggle()
  M.set(not M.locked)
end

function M.setup()
  local group = vim.api.nvim_create_augroup("layout_lock", { clear = true })

  -- WinResized and WinEnter catch a copy made with autocommands off (a plugin's
  -- `noautocmd split`), which never fires WinNew or BufWinEnter: the split
  -- still resizes its neighbour on the next redraw, and entering it counts too.
  vim.api.nvim_create_autocmd({ "TermOpen", "BufWinEnter", "WinNew", "WinResized", "WinEnter" }, {
    group = group,
    callback = function()
      vim.schedule(function()
        pin_all()
        dedupe()
        sync_focus()
      end)
    end,
  })

  -- WinClosed runs before the window leaves the layout, so its place in the
  -- layout and the panel sizes read here are still the ones to go back to.
  vim.api.nvim_create_autocmd("WinClosed", {
    group = group,
    callback = function(ev)
      local closing = tonumber(ev.match)
      -- Claude closes in focus mode: bring code back, not an empty screen
      if M.focus and closing and is_claude(closing) then
        M.focus = false
        local tab = vim.api.nvim_win_get_tabpage(closing)
        local sizes = {}
        for _, w in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
          if w ~= closing and not is_float(w) then
            sizes[w] = { width = vim.api.nvim_win_get_width(w), fixed = vim.wo[w].winfixwidth }
          end
        end
        vim.schedule(function()
          if vim.v.exiting == vim.NIL and vim.api.nvim_tabpage_is_valid(tab) then
            if #vim.tbl_filter(is_editor, vim.api.nvim_tabpage_list_wins(tab)) == 0 then
              local ea = vim.o.equalalways
              vim.o.equalalways = false
              local ok, win = pcall(vim.api.nvim_open_win, pick_buf(-1), true, { split = "right", win = -1 })
              -- the tree and the bar keep their width; the code gets the rest
              for w, size in pairs(sizes) do
                if vim.api.nvim_win_is_valid(w) then
                  pcall(vim.api.nvim_win_set_width, w, size.width)
                  vim.wo[w].winfixwidth = true
                end
              end
              vim.o.equalalways = ea
              for w, size in pairs(sizes) do
                if vim.api.nvim_win_is_valid(w) then
                  vim.wo[w].winfixwidth = size.fixed
                end
              end
              if ok then
                vim.cmd("stopinsert")
              end
            end
          end
          refresh_bar()
        end)
        return
      end
      if M.focus or not (M.locked and closing and is_editor(closing)) then
        return
      end
      local tab = vim.api.nvim_win_get_tabpage(closing)
      local sizes = {}
      for _, w in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
        if w ~= closing then
          if is_editor(w) then
            return -- another editor window stays; nothing to do
          end
          -- terminals, and the explorer's frame window
          if is_term_panel(w) or vim.bo[vim.api.nvim_win_get_buf(w)].filetype == "snacks_layout_box" then
            sizes[w] = { width = vim.api.nvim_win_get_width(w), height = vim.api.nvim_win_get_height(w) }
          end
        end
      end
      local closed_buf, where = ev.buf, slot(tab, closing)
      vim.schedule(function()
        restore(tab, closed_buf, where, sizes)
      end)
    end,
  })
end

return M
