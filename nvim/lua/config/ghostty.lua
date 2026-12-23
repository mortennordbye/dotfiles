-- Talk to the Ghostty process this nvim runs in: split, resize, focus, type.
--
-- The work is done by scripts/ghostty.js, which explains why it addresses the
-- process by pid. Calls take about 0.1 s, so they run in the background, one
-- at a time and in order.
--
-- macOS only (Ghostty's scripting support is AppleScript); available() is
-- false everywhere else, over SSH and in other terminals.

local M = {}

local SCRIPT = vim.fs.normalize(vim.fn.stdpath("config") .. "/scripts/ghostty.js")

---@class ghostty.Self
---@field pid integer the Ghostty process
---@field tty string the terminal nvim draws on, "/dev/ttys001"
---@field id? string Ghostty's id for that terminal

---@type ghostty.Self|false|nil nil: not looked up yet
local self

-- pid -> { ppid, tty, comm } for every process
local function processes()
  local out = {}
  local res = vim.system({ "ps", "-axo", "pid=,ppid=,tty=,comm=" }, { text = true }):wait()
  for line in (res.stdout or ""):gmatch("[^\n]+") do
    local pid, ppid, tty, comm = line:match("^%s*(%d+)%s+(%d+)%s+(%S+)%s+(.*)$")
    if pid then
      out[tonumber(pid)] = { ppid = tonumber(ppid), tty = tty, comm = comm }
    end
  end
  return out
end

-- Walk up from a process to the Ghostty it runs in.
---@param pid integer
---@return integer? ghostty, string? tty
local function owner(pid)
  local procs = processes()
  local tty
  local p = procs[pid]
  while p do
    if not tty and p.tty:find("^ttys") then
      tty = "/dev/" .. p.tty
    end
    if p.comm:find("/ghostty$") then
      return pid, tty
    end
    pid = p.ppid
    p = procs[pid]
  end
end

function M.available()
  if self == nil then
    self = false
    if
      vim.fn.has("mac") == 1
      and vim.env.TERM_PROGRAM == "ghostty"
      and vim.fn.executable("osascript") == 1
      and #vim.api.nvim_list_uis() > 0
    then
      local pid, tty = owner(vim.fn.getpid())
      if pid and tty then
        self = { pid = pid, tty = tty }
      end
    end
  end
  return self ~= false
end

---@param pid integer
---@param args string[]
local function argv(pid, args)
  return vim.list_extend({ "osascript", "-l", "JavaScript", SCRIPT, tostring(pid) }, args)
end

local queue, busy = {}, false

local function step()
  if busy or #queue == 0 then
    return
  end
  busy = true
  local job = table.remove(queue, 1)
  vim.system(argv(job.pid, job.args), { text = true }, function(res)
    vim.schedule(function()
      busy = false
      job.cb(res.code == 0, vim.trim(res.code == 0 and res.stdout or res.stderr or ""))
      step()
    end)
  end)
end

-- Run one command of scripts/ghostty.js. cb gets (ok, output or error).
---@param args string[]
---@param cb? fun(ok: boolean, out: string)
---@param pid? integer another Ghostty process
function M.run(args, cb, pid)
  if not pid and not M.available() then
    return
  end
  ---@diagnostic disable-next-line: need-check-nil, undefined-field
  queue[#queue + 1] = { pid = pid or self.pid, args = args, cb = cb or function() end }
  step()
end

-- The terminals of a Ghostty process, as id -> tty and tty -> id.
---@param cb fun(ids: table<string, string>?)
---@param pid? integer
function M.list(cb, pid)
  M.run({ "ls" }, function(ok, out)
    if not ok then
      return cb(nil)
    end
    local ids = {}
    for id, tty in out:gmatch("(%S+) (%S+)") do
      ids[id], ids[tty] = tty, id
    end
    cb(ids)
  end, pid)
end

-- The id of the terminal nvim runs in.
---@param cb fun(id: string?)
function M.me(cb)
  if not M.available() then
    return cb(nil)
  end
  ---@cast self ghostty.Self
  if self.id then
    return cb(self.id)
  end
  M.list(function(ids)
    self.id = ids and ids[self.tty]
    cb(self.id)
  end)
end

-- Ghostty actions on one terminal, such as "goto_split:right".
---@param id string
---@param actions string|string[]
---@param cb? fun(ok: boolean, out: string)
function M.act(id, actions, cb)
  M.run(vim.list_extend({ "act", id }, type(actions) == "table" and actions or { actions }), cb)
end

-- Start a command that must outlive this nvim (closing splits on exit).
---@param args string[]
function M.detach(args)
  if M.available() then
    ---@diagnostic disable-next-line: need-check-nil, undefined-field
    vim.system(argv(self.pid, args), { detach = true })
  end
end

-- Rows and columns of a terminal, nil once it is gone.
---@param tty string
---@return {rows: integer, cols: integer}?
function M.size(tty)
  local res = vim.system({ "stty", "-f", tty, "size" }, { text = true }):wait()
  local rows, cols = (res.stdout or ""):match("^(%d+) (%d+)")
  if rows and tonumber(cols) > 0 then
    return { rows = tonumber(rows), cols = tonumber(cols) }
  end
end

-- Pids of everything on a terminal, except login.
---@param tty string
---@return integer[]
function M.pids(tty)
  local res = vim.system({ "ps", "-t", vim.fs.basename(tty), "-o", "pid=,comm=" }, { text = true }):wait()
  local out = {}
  for pid, comm in (res.stdout or ""):gmatch("(%d+)%s+([^\n]+)") do
    if vim.fs.basename(vim.trim(comm)) ~= "login" then
      out[#out + 1] = tonumber(pid)
    end
  end
  return out
end

-- Type into the terminal a process runs in, in any Ghostty window. `enter`
-- presses Enter afterwards; `raw` sends the text as keypresses, not a paste.
---@param pid integer
---@param text string
---@param enter? boolean
---@param raw? boolean
---@param cb fun(ok: boolean)
function M.type_into(pid, text, enter, raw, cb)
  local ghostty, tty = owner(pid)
  if not ghostty or vim.fn.executable("osascript") ~= 1 then
    return cb(false)
  end
  M.list(function(ids)
    local id = ids and ids[tty]
    if not id then
      return cb(false)
    end
    local all = true
    local function note(ok)
      all = all and ok
    end
    if text ~= "" and raw then
      for ch in text:gmatch(".") do
        M.run({ "key", id, ch }, note, ghostty)
      end
    elseif text ~= "" then
      M.run({ "text", id, text }, note, ghostty)
    end
    if enter then
      M.run({ "key", id, "enter" }, note, ghostty)
    end
    M.run({ "ls" }, function(ok)
      cb(all and ok)
    end, ghostty)
  end, ghostty)
end

return M
