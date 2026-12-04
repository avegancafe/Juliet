vim.loader.enable()

function os.capture(cmd, raw)
	local f = assert(io.popen(cmd, 'r'))
	local s = assert(f:read('*a'))
	f:close()
	if raw then
		return s
	end
	s = string.gsub(s, '^%s+', '')
	s = string.gsub(s, '%s+$', '')
	s = string.gsub(s, '[\n\r]+', ' ')
	return s
end

local lazy_plugins_path = vim.fn.stdpath('data') .. '/lazy'
-- bootstrap hotpot.nvim
local hotpot_path = lazy_plugins_path .. '/hotpot.nvim'
if not vim.uv.fs_stat(hotpot_path) then
	vim.notify('Bootstrapping hotpot.nvim...', vim.log.levels.INFO)
	-- No --single-branch: a single-branch clone of a tag has no origin/HEAD,
	-- which makes lazy's lockfile update assert (lazy/manage/lock.lua) and
	-- truncate lazy-lock.json.
	vim.fn.system({
		'git',
		'clone',
		'--filter=blob:none',
		'--branch=v2.0.0',
		'https://github.com/rktjmp/hotpot.nvim.git',
		hotpot_path,
	})
end
vim.opt.rtp:prepend(hotpot_path)

require('hotpot')

-- Sync hotpot's config cache on every startup, before any Fennel module is
-- required, so .fnl edits made outside nvim (git pull, stow, other editors)
-- take effect on this boot. Otherwise the cache is only rebuilt when it is
-- missing or on BufWritePost, and edits apply one boot late or never.
do
	local ok, ctx = pcall(function()
		return require('hotpot.api').context(vim.fn.stdpath('config'))
	end)
	if ok and ctx then
		ctx.sync()
	end
end

require('Juliet')
require('Juliet.plugins')
require('Juliet.mappings')
require('Juliet.initializers')

if vim.g.juliet__restore_lazy_plugins then
	require('lazy.manage').restore()
end
