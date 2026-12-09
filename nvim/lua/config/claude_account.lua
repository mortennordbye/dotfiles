-- Claude account switch: start the Claude panel again as another claude-swap
-- (cswap) account and keep the chat, for example when one account hits its
-- 5-hour limit. <leader>aw and the account icon in the activity bar open it.
--
-- The panel starts Claude through the `claude-mapped` launcher (see
-- lua/plugins/claudecode.lua). The launcher reads CLAUDE_MAPPED_ACCOUNT and
-- runs `cswap run <account> --share-history`; without it, the folder's
-- `cswap map` entry applies. Because the history is shared, `--continue` as
-- the new account opens the same chat.
--
-- The choice holds for this nvim only. The default login, `cswap map` and
-- other terminals do not change. Both tools are optional: without them the
-- key and the icon are not there.

local M = {}

---@class claude_account.Choice
---@field number? integer nil: the folder default
---@field label string
---@field detail string

---@type claude_account.Choice? nil: the folder default
M.account = nil

function M.available()
  return vim.fn.executable("cswap") == 1 and vim.fn.executable("claude-mapped") == 1
end

-- Set up the plugin's terminal again, with the account in its environment and
-- in the panel's winbar. Only a panel opened after this uses it.
local function apply()
  local opts = LazyVim.opts("claudecode.nvim")
  local term = vim.deepcopy(opts.terminal or {})
  local env = vim.deepcopy(opts.env or {})
  if M.account then
    env.CLAUDE_MAPPED_ACCOUNT = tostring(M.account.number)
    local wo = vim.tbl_get(term, "snacks_win_opts", "wo")
    if wo and type(wo.winbar) == "string" then
      wo.winbar = wo.winbar:gsub("%s+$", "") .. " · " .. M.account.label .. " "
    end
  end
  require("claudecode.terminal").setup(term, opts.terminal_cmd, env)
end

-- Stop the running Claude, if there is one, and open the panel again. A
-- stopped Claude continues its chat; with no Claude running, a new one starts.
local function restart()
  local layout = package.loaded["config.layout"]
  local focus = layout and layout.focus
  local buf = require("claudecode.terminal").get_active_terminal_bufnr()
  if buf then
    -- the plugin reports a non-zero exit as an error; this stop is on purpose.
    -- Its handler is in a snacks augroup, which nvim_clear_autocmds without a
    -- group does not touch, so delete it by id.
    for _, ac in ipairs(vim.api.nvim_get_autocmds({ event = "TermClose", buffer = buf })) do
      vim.api.nvim_del_autocmd(ac.id)
    end
    vim.api.nvim_buf_delete(buf, { force = true })
    vim.cmd("ClaudeCode --continue")
  else
    vim.cmd("ClaudeCode")
  end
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
  vim.system(
    { "cswap", "list", "--json" },
    { text = true },
    vim.schedule_wrap(function(res)
      local ok, data = pcall(vim.json.decode, res.stdout or "", { luanil = { object = true, array = true } })
      if res.code ~= 0 or not ok or type(data) ~= "table" or type(data.accounts) ~= "table" then
        vim.notify("`cswap list` failed: " .. vim.trim(res.stderr or ""), vim.log.levels.ERROR)
        return
      end

      ---@type claude_account.Choice[]
      local choices = { { label = "Folder default", detail = "the account `cswap map` gives this folder" } }
      for _, a in ipairs(data.accounts) do
        local name = (a.alias and a.alias ~= "") and a.alias or a.email or ("account " .. a.number)
        choices[#choices + 1] = {
          number = a.number,
          label = string.format("%s (%d)", name, a.number),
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
        vim.notify("Claude now runs as " .. c.label)
      end)
    end)
  )
end

return M
