-- Claude Code panel (coder/claudecode.nvim, from lazyvim.plugins.extras.ai.claudecode).
--
-- This file replaces the old lua/plugins/claude.lua, which pulled in a SECOND
-- integration (greggh/claude-code.nvim) on <leader>cc. Two problems with that:
--
--   1. Both plugins were installed and each could start its own Claude session.
--   2. <leader>cc is LazyVim's "Run Codelens", which is a buffer-local LSP
--      mapping and therefore wins wherever a language server is attached. So
--      <leader>cc ran codelens, not Claude, in exactly the files you edit most.
--
-- The extra's keys are the <leader>a* group: ac toggle, af focus, ar resume,
-- aC continue, ab add buffer, as send selection, aa/ad accept/deny diff.
--
-- Terminal behaviour is snacks.nvim's; see lua/plugins/terminal.lua for why
-- snacks' double-<esc> mapping is turned off (it stole Claude's interrupt).
return {
  "coder/claudecode.nvim",
  init = function()
    -- Keep diffs off the activity bar (lua/config/activitybar.lua).
    --
    -- claudecode opens a diff in the first window that isn't a terminal, a
    -- float or a known sidebar. The bar is none of those and is the first
    -- window in the tab, so every diff targeted it and failed with E1513 (the
    -- bar has 'winfixbuf'), leaving stray splits of the Claude window behind.
    -- The window finder is local to the module with no option to extend it, so
    -- add the bar's filetype to its exclusion lists as the module loads, the
    -- same way lua/plugins/explorer.lua patches snacks.
    package.preload["claudecode.diff"] = function(name)
      package.preload[name] = nil
      local path = vim.api.nvim_get_runtime_file("lua/claudecode/diff.lua", false)[1]
      local src = table.concat(vim.fn.readfile(path), "\n")
      local patched, n = src:gsub(
        'or filetype == "snacks_layout_box"',
        'or filetype == "snacks_layout_box" or filetype == "activitybar"'
      )
      if n == 0 then
        vim.notify(
          "claudecode.diff changed upstream: diffs may land on the activity bar (see lua/plugins/claudecode.lua)",
          vim.log.levels.WARN
        )
        return dofile(path)
      end
      local diff = assert(loadstring(patched, "@" .. path))()
      -- Claude Focus hides the code window; give a diff one to open in
      -- (lua/config/layout.lua). Wrapped here because the plugin's own
      -- ClaudeCodeDiffOpened event fires only after the diff has opened.
      local setup = diff._setup_blocking_diff
      diff._setup_blocking_diff = function(...)
        local layout = require("config.layout")
        layout.before_diff()
        local ok, res = pcall(setup, ...)
        if not ok then
          layout.after_diff() -- no diff opened, so no close event comes
          error(res, 0)
        end
        return res
      end
      return diff
    end
    -- Claude opening a file ends Claude Focus first. Without a code window the
    -- plugin makes a split of its own, which squashes the file tree.
    package.preload["claudecode.tools.open_file"] = function(name)
      package.preload[name] = nil
      local tool = dofile(vim.api.nvim_get_runtime_file("lua/claudecode/tools/open_file.lua", false)[1])
      local handler = tool.handler
      tool.handler = function(...)
        require("config.layout").before_open()
        return handler(...)
      end
      return tool
    end
    vim.api.nvim_create_autocmd("User", {
      group = vim.api.nvim_create_augroup("claudecode_focus_diff", { clear = true }),
      pattern = "ClaudeCodeDiffClosed",
      callback = function()
        vim.schedule(function()
          require("config.layout").after_diff()
        end)
      end,
    })

    -- `nvim .` (or any single folder argument) is "start working in this
    -- project", so open the Claude panel alongside the explorer straight away,
    -- in Claude Focus.
    -- A file argument or a bare `nvim` (start screen) is left alone.
    vim.api.nvim_create_autocmd("VimEnter", {
      group = vim.api.nvim_create_augroup("claudecode_on_dir", { clear = true }),
      once = true,
      callback = function()
        if vim.fn.argc() ~= 1 or vim.fn.isdirectory(vim.fn.argv(0)) == 0 then
          return
        end
        if vim.fn.executable("claude-mapped") == 0 and vim.fn.executable("claude") == 0 then
          return -- Claude Code is not installed
        end
        -- after the explorer has claimed the left side
        vim.schedule(function()
          -- the extra lazy-loads on its keys, so the command isn't defined yet
          require("lazy").load({ plugins = { "claudecode.nvim" } })
          vim.cmd("ClaudeCode")
          -- start in Claude Focus: tree and Claude, no code window
          require("config.layout").set_focus(true)
        end)
      end,
    })
  end,
  opts = {
    -- The plugin starts the `claude` binary directly, so shell functions and
    -- aliases around it do not run. When a `claude-mapped` launcher is on PATH
    -- (an optional local wrapper, for example one that picks the account for
    -- the current folder), start Claude through it instead. It must accept
    -- the same arguments as `claude`.
    -- Images go through bin/claude-images: nvim loses parts of big ones
    -- without it (see lua/config/term_images.lua).
    terminal_cmd = require("config.term_images").wrap(
      vim.fn.executable("claude-mapped") == 1 and "claude-mapped" or nil
    ),

    -- Claude shows images only in terminals it knows, and nvim's is not one.
    -- lua/config/term_images.lua makes them work, so tell Claude to send them.
    env = require("config.term_images").supported() and { CLAUDE_CODE_FORCE_TERMINAL_IMAGES = "1" } or {},

    terminal = {
      split_side = "right",

      -- 0.30 is the plugin default. Most of the work is reading Claude, not
      -- the code, so Claude gets the larger share when the code shows. In
      -- Claude Focus (lua/config/layout.lua) it takes all the width; keep this
      -- the same as CLAUDE_SHARE there.
      split_width_percentage = 0.6,

      -- While a diff is open its two panes need the room, so give the
      -- terminal less. Restored automatically when the diff closes.
      diff_split_width_percentage = 0.4,

      snacks_win_opts = {
        wo = {
          -- Name the pane. Without this it is an unlabelled terminal sitting
          -- next to the editor, which is ambiguous once there is more than one
          -- split open. With cswap, the right end shows the account and a
          -- click on it switches account (lua/config/claude_account.lua).
          winbar = "%!v:lua.require'config.claude_account'.winbar()",
          number = false,
          relativenumber = false,
          signcolumn = "no",
          statuscolumn = "",
          cursorline = false,
        },
      },
    },
  },
}
