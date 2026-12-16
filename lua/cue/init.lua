local cache = require("cue.cache")
local config = require("cue.config")
local explain = require("cue.explain")
local llm = require("cue.llm")
local write = require("cue.write")

local M = {}

M.config = config.options

M.explain = explain.explain
M.ask = explain.ask
M.follow_up = explain.follow_up
M.refresh = explain.refresh
M.close = explain.close
M.write = write.write
M.stop_writing = write.stop

function M.clear_cache()
	cache.clear()
	vim.notify("cue: cache cleared")
end

function M.setup(opts)
	config.setup(opts)
	M.config = config.options

	local function set_hl()
		for group, spec in pairs(config.options.highlights) do
			vim.api.nvim_set_hl(0, group, spec)
		end
	end
	set_hl()
	vim.api.nvim_create_autocmd("ColorScheme", {
		group = vim.api.nvim_create_augroup("cue_hl", { clear = true }),
		callback = set_hl,
	})
	vim.api.nvim_create_autocmd("VimLeavePre", {
		group = vim.api.nvim_create_augroup("cue_sessions", { clear = true }),
		callback = function()
			llm.delete_sessions(explain.sessions(), true)
		end,
	})
	vim.api.nvim_create_user_command("Cue", function(o)
		M.explain(o.range > 0 and { o.line1, o.line2 } or nil)
	end, { range = true, desc = "Explain selection" })
	vim.api.nvim_create_user_command("CueAsk", function(o)
		M.ask(o.args ~= "" and o.args or nil, o.range > 0 and { o.line1, o.line2 } or nil)
	end, { range = true, nargs = "*", desc = "Ask a question about the selection" })
	vim.api.nvim_create_user_command("CueWrite", function(o)
		M.write(o.range > 0 and { o.line1, o.line2 } or nil)
	end, { range = true, desc = "Write code at the cursor or for the selected lines" })
	vim.api.nvim_create_user_command("CueClearCache", M.clear_cache, { desc = "Delete cached explanations" })
end

return M
