local M = {}

-- 一覧を開く。title は一覧の上に出す文字
local function start(opts, title)
  opts.uiParams = { ff = { floatingTitle = title } }
  vim.fn['goda_fi#start'](opts)
end

-- 一覧を開いて、絞り込みの入力を始める（goda-fi は開いたときに入力しない）
local function start_with_filter(opts, title)
  local id = vim.api.nvim_create_autocmd('User', {
    pattern = 'GodaFi:uiReady',
    once = true,
    callback = function()
      -- 描画の途中で入力を始めると、入力が終わるまで一覧が更新されない
      vim.schedule(function()
        vim.fn['goda_fi#ui#do_action']('openFilterWindow', {}, opts.name)
      end)
    end,
  })
  local ok, err = pcall(start, opts, title)
  if not ok then
    -- 残すと、次に開いた別の一覧で動いてしまう
    pcall(vim.api.nvim_del_autocmd, id)
    error(err, 0)
  end
end

M.setup = function()
  vim.keymap.set('n', '[goda-fi]', '<Nop>', { noremap = true })
  vim.keymap.set('n', ',', '[goda-fi]', { remap = true })

  -- grep の入力欄を浮動ウィンドウで開き、<CR>で rg を実行する
  _G.goda_fi_grep_action = function()
    local win_width = vim.api.nvim_win_get_width(0)
    local win_height = vim.api.nvim_win_get_height(0)

    local width = math.floor(win_width * 0.5)
    local height = 2
    local row = math.floor((win_height - height) / 2)
    local col = math.floor((win_width - width) / 2)

    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_set_option_value('buftype', 'nofile', { buf = buf })
    vim.api.nvim_set_option_value('bufhidden', 'wipe', { buf = buf })

    local win = vim.api.nvim_open_win(buf, true, {
      title = 'Grep word',
      relative = 'editor',
      width = width,
      height = height,
      row = row,
      col = col,
      border = 'rounded',
    })

    vim.cmd('startinsert')

    vim.keymap.set('n', '<CR>', function()
      local content = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      local input_text = table.concat(content, '\n')
      vim.api.nvim_win_close(win, true)
      if vim.api.nvim_buf_is_valid(buf) then
        vim.api.nvim_buf_delete(buf, { force = true })
      end

      start({
        name = 'grep',
        sources = { { name = 'rg', params = { input = string.gsub(input_text, '\n', ' ') } } },
      }, 'Grep word')
    end, { noremap = true, buffer = buf })
  end

  vim.keymap.set('n', '[goda-fi]g', _G.goda_fi_grep_action, { noremap = true })

  vim.keymap.set('n', '[goda-fi],', function()
    -- sources を省くと main.go の既定（ファイル、バッファ、レジスタ、履歴）を使う
    start_with_filter({ name = 'files' }, 'File Search')
  end, { noremap = true })

  vim.keymap.set('n', '[goda-fi]b', function()
    start_with_filter({ name = 'buffers', sources = { 'buffer' } }, 'Buffer List')
  end, { noremap = true })

  vim.keymap.set('n', '[goda-fi]m', function()
    start_with_filter({ name = 'mru', sources = { 'fileold' } }, 'Recent Files (MRU)')
  end, { noremap = true })

  vim.keymap.set('n', '[goda-fi]r', function()
    start_with_filter({ name = 'registers', sources = { 'register' } }, 'Register List')
  end, { noremap = true })

  vim.keymap.set('n', '[goda-fi]w', function()
    local word = vim.fn.expand('<cword>')
    start({
      name = 'grep',
      sources = { { name = 'rg', params = { input = word } } },
    }, 'Grep: ' .. word)
  end, { noremap = true })

  -- git の変更ファイル。絞り込みは始めない
  vim.keymap.set('n', '[goda-fi]d', function()
    start({
      name = 'gitdiff',
      sources = { 'gitdiff' },
    }, 'Git Diff Files [●=staged | M=modified +=added -=deleted R=renamed]')
  end, { noremap = true, desc = 'List git diff files' })

  -- 一覧でのキー
  vim.api.nvim_create_autocmd('FileType', {
    pattern = 'goda-fi-ff',
    callback = function(ev)
      local o = { noremap = true, buffer = ev.buf }
      vim.keymap.set('n', '<CR>', "<Cmd>call goda_fi#ui#do_action('itemAction')<CR>", o)
      vim.keymap.set('n', 'v', "<Cmd>call goda_fi#ui#do_action('itemAction', #{name: 'open', params: #{command: 'vsplit'}})<CR>", o)
      vim.keymap.set('n', 's', "<Cmd>call goda_fi#ui#do_action('itemAction', #{name: 'open', params: #{command: 'split'}})<CR>", o)
      vim.keymap.set('n', 'i', "<Cmd>call goda_fi#ui#do_action('openFilterWindow')<CR>", o)
      vim.keymap.set('n', 'p', "<Cmd>call goda_fi#ui#do_action('preview', #{toggle: v:true})<CR>", o)
      vim.keymap.set('n', '<Esc>', "<Cmd>call goda_fi#ui#do_action('quit')<CR>", o)
    end,
  })
end

return M
