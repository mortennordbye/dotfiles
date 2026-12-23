-- Claude account switch: start the Claude panel again as another claude-swap
-- (cswap) account and keep the chat, for example when one account hits its
-- 5-hour limit. The account label at the right of the panel's winbar shows
-- which account runs; click it, or press <leader>aw, to pick another.
--
-- The panel starts Claude through the `claude-mapped` launcher (see
-- lua/plugins/claudecode.lua). The launcher reads CLAUDE_MAPPED_ACCOUNT and
-- runs `cswap run <account> --share-history`; without it, the folder's
-- `cswap map` entry applies. Because the history is shared, the new account
-- resumes the panel's own chat (`--resume <id>`). The id comes from the
-- sessions/<pid>.json file Claude Code keeps for each running process; not
-- `--continue`, which takes the newest chat in the folder, and that can be a
-- Claude in another window.
--
-- The choice holds for this nvim only. The default login, `cswap map` and
-- other terminals do not change. Both tools are optional: without them the
-- winbar is the plain title and the key is not there.

local M = {}

local TITLE = " Claude Code "

---@class claude_account.Choice
---@field number? integer nil: the folder default
---@field label string
---@field detail string

---@type claude_account.Choice? nil: the folder default
M.account = nil

---@type table[]? accounts from `cswap list --json`, nil until loaded
local accounts
---@type {path: string, number: integer}[] from `cswap map`
local mappings = {}
local loading = false
local available ---@type boolean?

function M.available()
  if available == nil then
    available = vim.fn.executable("cswap") == 1 and vim.fn.executable("claude-mapped") == 1
  end
  return available
end

---@param a table one account from `cswap list --json`
local function name(a)
  local n = (a.alias and a.alias ~= "") and a.alias or a.email or "account"
  return string.format("%s (%d)", n, a.number)
end

-- The account the folder default runs as: the longest `cswap map` path that
-- holds nvim's folder, else the default login.
---@return table?
local function folder_account()
  local cwd, best = vim.fn.getcwd(), nil
  for _, m in ipairs(mappings) do
    if (cwd == m.path or vim.startswith(cwd, m.path .. "/")) and (not best or #m.path > #best.path) then
      best = m
    end
  end
  for _, a in ipairs(accounts or {}) do
    if (best and a.number == best.number) or (not best and a.active) then
      return a
    end
  end
end

-- Read the accounts and the folder mappings from cswap, then call done (or
-- report the error).
---@param done? fun()
local function load(done)
  loading = true
  vim.system({ "cswap", "list", "--json" }, { text = true }, function(res)
    local ok, data = pcall(vim.json.decode, res.stdout or "", { luanil = { object = true, array = true } })
    vim.system({ "cswap", "map" }, { text = true }, function(map_res)
      vim.schedule(function()
        loading = false
        if res.code ~= 0 or not ok or type(data) ~= "table" or type(data.accounts) ~= "table" then
          vim.notify("`cswap list` failed: " .. vim.trim(res.stderr or ""), vim.log.levels.ERROR)
          return
        end
        accounts = data.accounts
        -- lines look like "  /path → 2: user@example.com [org]"
        mappings = {}
        for line in (map_res.stdout or ""):gmatch("[^\n]+") do
          local path, num = line:match("^%s+(/.-) → (%d+):")
          if path then
            mappings[#mappings + 1] = { path = path, number = tonumber(num) }
          end
        end
        vim.cmd("redrawstatus!")
        if done then
          done()
        end
      end)
    end)
  end)
end

-- The Claude panel's winbar ('winbar' runs it on each redraw).
function M.winbar()
  local label = M.label()
  if not label then
    return TITLE
  end
  return TITLE .. "%=%@v:lua.ClaudeAccountClick@ " .. label:gsub("%%", "%%%%") .. " ▾ %X"
end

-- The account Claude runs as, nil without cswap. The statusline shows it when
-- Claude is in a Ghostty split, which has no winbar (lua/plugins/lualine.lua).
---@return string?
function M.label()
  if not M.available() then
    return
  end
  if not accounts and not loading then
    load()
  end
  local label = M.account and M.account.label
  if not label then
    local a = folder_account()
    label = a and name(a) or "account"
  end
  return label
end

---@diagnostic disable-next-line: duplicate-set-field
function _G.ClaudeAccountClick()
  M.pick()
end

-- Set up the plugin's terminal again with the account in its environment.
-- Only a panel opened after this uses it.
local function apply()
  local opts = LazyVim.opts("claudecode.nvim")
  local env = vim.deepcopy(opts.env or {})
  if M.account then
    env.CLAUDE_MAPPED_ACCOUNT = tostring(M.account.number)
  end
  require("claudecode.terminal").setup(vim.deepcopy(opts.terminal or {}), opts.terminal_cmd, env)
end

-- The pid and all the processes under it. The terminal job is the launcher;
-- with cswap, Claude runs as a child of `cswap run`.
---@param pid integer
---@return integer[]
local function descendants(pid)
  local out, queue = {}, { pid }
  while #queue > 0 do
    local p = table.remove(queue, 1)
    out[#out + 1] = p
    local res = vim.system({ "pgrep", "-P", tostring(p) }, { text = true }):wait()
    for child in (res.stdout or ""):gmatch("%d+") do
      queue[#queue + 1] = tonumber(child)
    end
  end
  return out
end

-- The chat the Claude among these processes runs, or nil when it has none to
-- resume. Claude Code keeps <config>/sessions/<pid>.json for each running
-- process; with cswap the config folder is the account's profile.
---@param pids integer[]
---@return string?
local function session_of(pids)
  local config = vim.env.CLAUDE_CONFIG_DIR or vim.fn.expand("~/.claude")
  local dirs = { config .. "/sessions" }
  vim.list_extend(dirs, vim.fn.glob(vim.fn.expand("~") .. "/.claude-swap-backup/sessions/*/sessions", false, true))
  for _, p in ipairs(pids) do
    for _, dir in ipairs(dirs) do
      local file = dir .. "/" .. p .. ".json"
      if vim.uv.fs_stat(file) then
        local read, data = pcall(vim.json.decode, table.concat(vim.fn.readfile(file), "\n"))
        local id = read and type(data) == "table" and data.sessionId
        -- a chat with no messages yet has no transcript and can't be resumed
        if type(id) == "string" and #vim.fn.glob(config .. "/projects/*/" .. id .. ".jsonl", false, true) > 0 then
          return id
        end
        return
      end
    end
  end
end

-- Stop the running Claude, if there is one, and open the panel again. The new
-- Claude resumes the old one's chat; with no chat to resume, a new one starts.
local function restart()
  local split = require("config.claude_split")
  if split.is_available() then
    local layout = require("config.layout")
    local focus = layout.focus
    local id = session_of(split.pids()) -- read before the stop removes the file
    split.close(function()
      layout.focus = focus -- closing Claude ends Claude Focus
      if focus then
        layout.set_focus(true, id and "--resume " .. id)
      else
        vim.cmd("ClaudeCode" .. (id and " --resume " .. id or ""))
      end
    end)
    return
  end
  local layout = package.loaded["config.layout"]
  local focus = layout and layout.focus
  local buf = require("claudecode.terminal").get_active_terminal_bufnr()
  local ok, pid = pcall(vim.fn.jobpid, buf and vim.b[buf].terminal_job_id)
  local id = ok and session_of(descendants(pid)) -- read before the stop removes the file
  if focus then
    -- Claude Focus puts a code window back when Claude closes; the panel
    -- comes straight back here, so it should not
    layout.focus = false
  end
  if buf then
    -- the plugin reports a non-zero exit as an error; this stop is on purpose.
    -- Its handler is in a snacks augroup, which nvim_clear_autocmds without a
    -- group does not touch, so delete it by id.
    for _, ac in ipairs(vim.api.nvim_get_autocmds({ event = "TermClose", buffer = buf })) do
      vim.api.nvim_del_autocmd(ac.id)
    end
    -- Close the panel's window before the buffer goes. Deleting the buffer of
    -- the current window (a click on the winbar makes it current) loads
    -- another buffer into it; snacks then swaps the terminal back, which
    -- Lock Layout's 'winfixbuf' refuses (E1513). The snacks close also
    -- handles the last-window case and removes those autocmds.
    require("claudecode.terminal").close()
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_delete(buf, { force = true })
    end
  end
  vim.cmd("ClaudeCode" .. (id and " --resume " .. id or ""))
  -- closing the panel ends Claude Focus (lua/config/layout.lua); put it back
  if focus and layout.set_focus then
    layout.set_focus(true)
  end
end

---@param u? {pct?: number}
local function pct(u)
  return u and u.pct and string.format("%d%%", u.pct) or "?"
end

---@param a table one account from `cswap list --json`
local function usage(a)
  local u = a.usage
  if not u then
    return "usage unknown"
  end
  local s = "5h " .. pct(u.fiveHour) .. " · 7d " .. pct(u.sevenDay)
  if u.fiveHour and (u.fiveHour.pct or 0) >= 100 and u.fiveHour.clock then
    s = s .. " · free at " .. u.fiveHour.clock
  end
  return s
end

---@param c claude_account.Choice
local function current(c)
  return (M.account and M.account.number) == c.number
end

-- Ask which account the Claude panel uses, then restart it as that account.
function M.pick()
  load(function()
    local fa = folder_account()
    ---@type claude_account.Choice[]
    local choices = {
      { label = "Folder default", detail = "what `cswap map` gives this folder" .. (fa and ": " .. name(fa) or "") },
    }
    for _, a in ipairs(accounts or {}) do
      choices[#choices + 1] = {
        number = a.number,
        label = name(a),
        detail = usage(a) .. (a.active and " · default login" or ""),
      }
    end

    vim.ui.select(choices, {
      prompt = "Claude account (restarts the panel, keeps the chat)",
      format_item = function(c)
        return (current(c) and "● " or "  ") .. c.label .. "  " .. c.detail
      end,
    }, function(c)
      if not c or current(c) then
        return
      end
      M.account = c.number and c or nil
      require("lazy").load({ plugins = { "claudecode.nvim" } })
      apply()
      restart()
      vim.notify("Claude now runs as " .. (c.number and c.label or "the folder default"))
    end)
  end)
end

return M
