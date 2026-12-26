-- goda-pm（Go製のプラグインマネージャー）の起動と操作
local M = {}

-- 状態の読み込みと作成に必要なリポジトリ
local BOOTSTRAP_REPOS = {
  'Shougo/goda-pm.vim',
  'Shougo/goda.vim',
  'Shougo/goda-pm-ext-lazy.vim',
}

local function base_dir()
  local cache = os.getenv('XDG_CACHE_HOME') or ''
  -- XDG の仕様どおり、空と相対パスは無視する（開いた場所のコードを読み込まないため）
  if not vim.startswith(cache, '/') then
    cache = os.getenv('HOME') .. '/.cache'
  end
  return cache .. '/goda-pm'
end

-- リポジトリがなければクローンする。失敗したらエラーにする
local function ensure_repo(base, repo)
  local dir = base .. '/repos/github.com/' .. repo
  if vim.fn.isdirectory(dir) == 0 then
    vim.notify('goda-pm: ' .. repo .. 'をインストールしています...')
    local out = vim.fn.system({ 'git', 'clone', 'https://github.com/' .. repo, dir })
    if vim.v.shell_error ~= 0 then
      error(repo .. 'のクローンに失敗しました: ' .. out)
    end
  end
  return dir
end

-- 状態がないときに、VimEnter で作る
local function make_state_on_enter(base)
  vim.api.nvim_create_autocmd('VimEnter', {
    once = true,
    callback = function()
      vim.fn['goda_pm#make_state'](base)
    end,
  })
end

-- 状態の作成が終わるたびに、再起動を促す
local function notify_state_made()
  vim.api.nvim_create_autocmd('User', {
    pattern = 'GodaPm:makeStatePost',
    callback = function()
      vim.notify('goda-pm: 状態を作成しました。Neovimを再起動してください')
    end,
  })
end

local function define_commands(base)
  vim.api.nvim_create_user_command('PmInstall', function()
    vim.fn['goda_pm#async_ext_action']('installer', 'install')
  end, {})

  vim.api.nvim_create_user_command('PmUpdate', function()
    vim.fn['goda_pm#async_ext_action']('installer', 'update')
  end, {})

  vim.api.nvim_create_user_command('PmRefresh', function()
    vim.fn['goda_pm#clear_state']()
    vim.fn['goda_pm#make_state'](base)
  end, {})

  vim.api.nvim_create_user_command('PmClean', function()
    -- 使用されていないプラグインを取得
    local unused = vim.fn['goda_pm#check_clean']()

    -- 起動に必要なプラグインは消さない
    local function should_exclude(path)
      return string.match(path, '/goda%-pm%.vim$')
        or string.match(path, '/goda%-pm%-ext%-lazy%.vim$')
        or string.match(path, '/goda%.vim$')
    end

    local filtered = {}
    for _, path in ipairs(unused) do
      if not should_exclude(path) then
        table.insert(filtered, path)
      end
    end

    if vim.tbl_isempty(filtered) then
      vim.notify('使用されていないプラグインはありません')
      return
    end

    print('以下のプラグインが使用されていません:')
    for i, path in ipairs(filtered) do
      print(i .. ': ' .. path)
    end

    local confirm = vim.fn.input('これらのプラグインを削除しますか？ (y/n): ')
    if confirm:lower() ~= 'y' then
      print('削除をキャンセルしました')
      return
    end

    for _, path in ipairs(filtered) do
      if vim.fn.delete(path, 'rf') == 0 then
        print('削除しました: ' .. path)
      else
        vim.notify('削除できませんでした: ' .. path, vim.log.levels.ERROR)
      end
    end

    vim.fn['goda_pm#clear_state']()
    vim.fn['goda_pm#make_state'](base)
  end, {})
end

M.setup = function()
  local base = base_dir()
  vim.fn.mkdir(base, 'p')
  -- toml/ のパスは $GODA_PM_CONFIG_DIR から解決される
  vim.env.GODA_PM_CONFIG_DIR = vim.fn.stdpath('config')

  for _, repo in ipairs(BOOTSTRAP_REPOS) do
    vim.opt.runtimepath:prepend(ensure_repo(base, repo))
  end

  if vim.fn['goda_pm#min#load_state'](base) == 1 then
    make_state_on_enter(base)
  end

  notify_state_made()
  define_commands(base)
end

return M
