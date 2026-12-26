local M = {}

M.setup = function()
  -- goda-cmp は実行ファイルがないと補完を始めないため、初回だけ先にビルドする
  if vim.fn.executable(vim.fn.stdpath('cache') .. '/goda-cmp/goda-cmp') == 0 then
    vim.cmd('runtime autoload/goda_cmp.vim')
    vim.fn['goda#rebuild']('cmp')
  end
  vim.fn['goda_cmp#enable']()

  -- pum の操作は goda-cmp の補完中に効く
  vim.keymap.set('i', '<C-n>', '<Cmd>call pum#map#insert_relative(+1)<CR>', { noremap = true })
  vim.keymap.set('i', '<C-p>', '<Cmd>call pum#map#insert_relative(-1)<CR>', { noremap = true })
  vim.keymap.set('i', '<C-k>', '<Cmd>call pum#map#confirm()<CR>', { noremap = true })
  vim.keymap.set('i', '<C-e>', '<Cmd>call pum#map#cancel()<CR>', { noremap = true })
  vim.keymap.set('i', '<PageDown>', '<Cmd>call pum#map#insert_relative(+1)<CR>', { noremap = true })
  vim.keymap.set('i', '<PageUp>', '<Cmd>call pum#map#insert_relative(-1)<CR>', { noremap = true })

  vim.keymap.set('n', ':', '<Cmd>lua CommandlinePre()<CR>:', { noremap = true })
  vim.keymap.set('n', ';', '<Cmd>lua CommandlinePre()<CR>:', { noremap = true })

  function CommandlinePost()
    vim.keymap.del('c', '<Tab>')
    vim.keymap.del('c', '<S-Tab>')
    vim.keymap.del('c', '<C-n>')
    vim.keymap.del('c', '<C-p>')
    vim.keymap.del('c', '<C-y>')
    vim.keymap.del('c', '<C-e>')
  end

  function CommandlinePre()
    vim.keymap.set('c', '<Tab>', '<Cmd>lua vim.fn["pum#map#insert_relative"](1)<CR>', { noremap = true })
    vim.keymap.set('c', '<S-Tab>', '<Cmd>lua vim.fn["pum#map#insert_relative"](-1)<CR>', { noremap = true })
    vim.keymap.set('c', '<C-n>', '<Cmd>lua vim.fn["pum#map#insert_relative"](1)<CR>', { noremap = true })
    vim.keymap.set('c', '<C-p>', '<Cmd>lua vim.fn["pum#map#insert_relative"](-1)<CR>', { noremap = true })
    vim.keymap.set('c', '<C-y>', '<Cmd>lua vim.fn["pum#map#confirm"]()<CR>', { noremap = true })
    vim.keymap.set('c', '<C-e>', '<Cmd>lua vim.fn["pum#map#cancel"]()<CR>', { noremap = true })

    vim.api.nvim_create_autocmd('User', {
      pattern = 'GodaCmpCmdlineLeave',
      callback = function()
        CommandlinePost()
      end,
      once = true,
    })

    vim.fn['goda_cmp#enable_cmdline']()
  end
end

return M
