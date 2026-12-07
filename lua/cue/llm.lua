local agy = require("cue.agy")
local claude = require("cue.claude")
local config = require("cue.config")
local http = require("cue.http")

local M = {}

M.providers = { "claude", "lmstudio", "gemini" }

function M.server()
	local o = config.options
	if o.provider == "lmstudio" then
		return { name = "LM Studio", url = o.lmstudio.url, model = o.lmstudio.model, api_key = o.lmstudio.api_key }
	end
end

function M.available()
	local name = config.options.provider
	if not vim.tbl_contains(M.providers, name) then
		vim.notify(
			("cue: unknown provider %q (use %s)"):format(tostring(name), table.concat(M.providers, ", ")),
			vim.log.levels.ERROR
		)
		return false
	end
	if name == "claude" then
		return claude.available()
	end
	if name == "gemini" then
		return agy.available()
	end
	if vim.fn.executable("curl") == 0 then
		vim.notify("cue: `curl` not found in PATH", vim.log.levels.ERROR)
		return false
	end
	return true
end

function M.spawn(opts)
	local server = M.server()
	if server then
		return http.spawn(server, opts)
	end
	if config.options.provider == "gemini" then
		return agy.spawn(opts)
	end
	return claude.spawn(opts)
end

function M.delete_sessions(ids, wait)
	if config.options.provider == "gemini" then
		agy.delete_sessions(ids, wait)
	elseif config.options.provider == "claude" then
		claude.delete_sessions(ids)
	end
end

function M.id()
	local o = config.options
	if o.provider == "lmstudio" then
		return "lmstudio:" .. (o.lmstudio.model or "")
	elseif o.provider == "gemini" then
		return "gemini:" .. (o.gemini.model or "")
	end
	return o.model or ""
end

return M
