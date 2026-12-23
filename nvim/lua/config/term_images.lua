-- Images from programs in nvim's terminal, such as Claude Code's thumbnails.
--
-- With the kitty graphics protocol a program sends the picture as an escape
-- sequence and marks its place with ordinary text cells (U+10EEEE, the image id
-- in their colour). nvim's terminal keeps those cells but drops the sequence.
-- It does hand it to TermRequest, so pass it on to the terminal nvim runs in,
-- which then draws the picture over the cells. They are plain text to nvim, so
-- scrolling, splits and floats all work.
--
-- Pictures placed at the cursor instead of with cells (no U=1) are not passed
-- on: the outer terminal would draw them wherever nvim's cursor is.

local M = {}

local ESC = "\27"

---@param control string "a=T,U=1,i=5"
---@return table<string, string>
local function parse(control)
  local keys = {}
  for k, v in control:gmatch("(%a)=([^,]*)") do
    keys[k] = v
  end
  return keys
end

-- Neovim 0.12, in a terminal that draws pictures over cells.
function M.supported()
  return vim.api.nvim_ui_send ~= nil and (vim.env.TERM_PROGRAM == "ghostty" or vim.env.KITTY_WINDOW_ID ~= nil)
end

-- Up to 0.13 nvim loses an escape sequence now and then, and a big image is
-- hundreds of them; one lost and the picture stays blank. bin/claude-images runs
-- the command and sends each image as one short sequence with a file name. The
-- terminal in nvim 0.14 does not have the bug.
---@param cmd string? the command to run, "claude" when nil
---@return string? # the command to give claudecode.nvim
function M.wrap(cmd)
  local relay = vim.fn.stdpath("config") .. "/bin/claude-images"
  if vim.fn.has("nvim-0.14") == 1 or not M.supported() or vim.fn.executable("python3") == 0 then
    return cmd
  end
  if vim.fn.executable(relay) == 0 then
    return cmd
  end
  return ("'%s' %s"):format(relay, cmd or "claude")
end

function M.setup()
  if not M.supported() then
    return
  end
  -- A picture comes in chunks. Collect them per terminal, so two programs
  -- can't mix theirs. `false` while the picture is one to drop: only its first
  -- chunk says what kind it is.
  local pending = {} ---@type table<integer, string[]|false>

  vim.api.nvim_create_autocmd("TermRequest", {
    group = vim.api.nvim_create_augroup("term_images", { clear = true }),
    callback = function(ev)
      local seq = ev.data.sequence ---@type string
      local control = seq:match("^" .. ESC .. "_G([^;]*)")
      if not control then
        return
      end
      local keys = parse(control)
      if keys.a == "q" then
        -- "can you show images?"
        vim.api.nvim_chan_send(vim.bo[ev.buf].channel, ("%s_Gi=%s;OK%s\\"):format(ESC, keys.i or "0", ESC))
        return
      end
      local chunks = pending[ev.buf]
      if chunks == nil then
        local placed_by_cells = keys.U == "1" or keys.a == "t" or keys.a == nil
        local own_delete = keys.a == "d" and keys.i ~= nil
        chunks = (placed_by_cells or own_delete) and {} or false
      end
      if chunks then
        chunks[#chunks + 1] = seq .. ESC .. "\\"
      end
      if keys.m == "1" then
        pending[ev.buf] = chunks
        return
      end
      pending[ev.buf] = nil
      if chunks then
        vim.api.nvim_ui_send(table.concat(chunks))
      end
    end,
  })
  vim.api.nvim_create_autocmd("TermClose", {
    group = "term_images",
    callback = function(ev)
      pending[ev.buf] = nil
    end,
  })
end

return M
