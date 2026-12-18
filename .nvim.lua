-- Project config for this repository (loaded via `vim.o.exrc`)

-- Show MyAnimeList cover art in a float when the cursor rests on a MAL link
local root = vim.fs.dirname(vim.fs.normalize(debug.getinfo(1, 'S').source:sub(2)))
local cache_file = root .. '/.mal_covers.json'
local cache ---@type table<string, string>
local pending = {} ---@type table<string, boolean>
local hover ---@type { win: snacks.win, img: snacks.image.Placement, key: string, buf: number }?

local function load_cache()
  if cache then
    return cache
  end
  cache = {}
  if vim.fn.filereadable(cache_file) == 1 then
    local ok, data = pcall(vim.json.decode, table.concat(vim.fn.readfile(cache_file), '\n'))
    if ok and type(data) == 'table' then
      cache = data
    end
  end
  return cache
end

-- one entry per line, sorted, so git diffs stay readable
local function save_cache()
  local keys = vim.tbl_keys(cache)
  table.sort(keys)
  local lines = { '{' }
  for i, key in ipairs(keys) do
    local entry = ('  %s: %s'):format(vim.json.encode(key), vim.json.encode(cache[key]))
    lines[#lines + 1] = entry .. (i < #keys and ',' or '')
  end
  lines[#lines + 1] = '}'
  vim.fn.writefile(lines, cache_file)
end

--- Returns `anime/123` or `manga/123` if the cursor is on a MAL link
---@return string?
local function key_at_cursor()
  local line = vim.api.nvim_get_current_line()
  local col = vim.api.nvim_win_get_cursor(0)[2] + 1
  local pattern = 'https?://myanimelist%.net/(%a+)/(%d+)[^%s)]*'
  local init = 1
  while true do
    local s, e, kind, id = line:find(pattern, init)
    if not s then
      return
    end
    if kind == 'anime' or kind == 'manga' then
      -- extend the range to the `[title](` part of a markdown link
      local start = s
      if line:sub(s - 2, s - 1) == '](' then
        local open = line:sub(1, s - 3):match '.*()%['
        start = open or s
      end
      local stop = line:sub(e + 1, e + 1) == ')' and e + 1 or e
      if col >= start and col <= stop then
        return kind .. '/' .. id
      end
    end
    init = e + 1
  end
end

local function close()
  if hover then
    hover.win:close()
    hover.img:close()
    hover = nil
  end
end

---@param key string
---@param url string
local function show(key, url)
  close()
  local doc = Snacks.image.config.doc
  local win = Snacks.win(Snacks.win.resolve(doc, 'snacks_image', {
    show = false,
    enter = false,
    wo = { winblend = Snacks.image.terminal.env().placeholders and 0 or nil },
  }))
  win:open_buf()
  local updated = false
  local opts = Snacks.config.merge({}, doc, {
    inline = false,
    max_width = 30,
    max_height = 20,
    on_update_pre = function()
      if hover and not updated then
        updated = true
        local loc = hover.img:state().loc
        win.opts.width = loc.width
        win.opts.height = loc.height
        win:show()
      end
    end,
  })
  hover = {
    win = win,
    key = key,
    buf = vim.api.nvim_get_current_buf(),
    img = Snacks.image.placement.new(win.buf, url, opts),
  }
end

local function on_hold()
  if vim.fn.mode() ~= 'n' then
    return close()
  end
  local key = key_at_cursor()
  if not key then
    return close()
  end
  if hover and hover.key == key and hover.win:valid() then
    return
  end

  local url = load_cache()[key]
  if url then
    return show(key, url)
  end
  if pending[key] then
    return
  end

  pending[key] = true
  local buf = vim.api.nvim_get_current_buf()
  vim.system(
    { 'curl', '-sfL', '--max-time', '15', 'https://myanimelist.net/' .. key },
    { text = true },
    vim.schedule_wrap(function(res)
      pending[key] = nil
      local cover = (res.stdout or ''):match '<meta property="og:image" content="([^"]+)"'
      if not cover then
        return
      end
      cache[key] = cover
      save_cache()
      -- only show if the cursor is still on the same link
      if vim.api.nvim_get_current_buf() == buf and vim.fn.mode() == 'n' and key_at_cursor() == key then
        show(key, cover)
      end
    end)
  )
end

-- close the float once the cursor leaves the link it belongs to
local function on_move()
  if hover and (hover.buf ~= vim.api.nvim_get_current_buf() or key_at_cursor() ~= hover.key) then
    close()
  end
end

---@param buf number
local function attach(buf)
  if not (Snacks and Snacks.image and Snacks.image.supports_terminal()) then
    return
  end
  if not vim.startswith(vim.fs.normalize(vim.api.nvim_buf_get_name(buf)), root .. '/') then
    return
  end
  local group = vim.api.nvim_create_augroup('MalCover' .. buf, { clear = true })
  vim.api.nvim_create_autocmd('CursorHold', { group = group, buffer = buf, callback = on_hold })
  vim.api.nvim_create_autocmd('CursorMoved', { group = group, buffer = buf, callback = on_move })
  vim.api.nvim_create_autocmd({ 'InsertEnter', 'BufLeave', 'WinLeave' }, {
    group = group,
    buffer = buf,
    callback = close,
  })
end

vim.api.nvim_create_autocmd('FileType', {
  pattern = 'markdown',
  group = vim.api.nvim_create_augroup('MalCover', { clear = true }),
  callback = function(ev)
    attach(ev.buf)
  end,
})
