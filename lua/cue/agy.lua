local config = require("cue.config")

local M = {}

local server = nil

local function workdir()
	local dir = vim.fn.stdpath("cache") .. "/cue-agy"
	vim.fn.mkdir(dir, "p")
	return dir
end

local function send(s, msg)
	pcall(function()
		s.job:write(vim.json.encode(msg) .. "\n")
	end)
end

local function request(s, method, params, cb)
	s.next_id = s.next_id + 1
	s.pending[s.next_id] = cb or function() end
	send(s, { jsonrpc = "2.0", id = s.next_id, method = method, params = params })
end

local function notify(s, method, params)
	send(s, { jsonrpc = "2.0", method = method, params = params })
end

local function reject_permission(s, msg)
	local option
	for _, o in ipairs(msg.params.options or {}) do
		if o.kind == "reject_once" or (o.kind == "reject_always" and not option) then
			option = o.optionId
		end
	end
	local outcome = option and { outcome = "selected", optionId = option } or { outcome = "cancelled" }
	send(s, { jsonrpc = "2.0", id = msg.id, result = { outcome = outcome } })
end

local function on_message(s, msg)
	if msg.id ~= nil and msg.method then
		if msg.method == "session/request_permission" then
			reject_permission(s, msg)
		else
			send(s, { jsonrpc = "2.0", id = msg.id, error = { code = -32601, message = "Not supported by cue" } })
		end
	elseif msg.id ~= nil then
		local cb = s.pending[msg.id]
		s.pending[msg.id] = nil
		if cb then
			cb(msg.error, msg.result)
		end
	elseif msg.method == "session/update" then
		local update = msg.params.update or {}
		local on_text = s.sessions[msg.params.sessionId]
		local content = update.content
		if on_text and update.sessionUpdate == "agent_message_chunk" and content and content.type == "text" then
			on_text(content.text)
		end
	end
end

local function fail(s, err)
	s.failed = err
	local pending, waiting = s.pending, s.waiting
	s.pending, s.waiting = {}, {}
	for _, cb in pairs(pending) do
		cb({ message = err })
	end
	for _, cb in ipairs(waiting) do
		cb(nil, err)
	end
end

local function start()
	local o = config.options.gemini
	local s = { next_id = 0, pending = {}, sessions = {}, waiting = {}, buf = "", stderr = "" }
	server = s
	s.job = vim.system({ o.cmd, "acp", "--sandbox" }, {
		cwd = workdir(),
		stdin = true,
		stdout = function(_, data)
			if not data then
				return
			end
			s.buf = s.buf .. data
			while true do
				local nl = s.buf:find("\n", 1, true)
				if not nl then
					break
				end
				local line = s.buf:sub(1, nl - 1)
				s.buf = s.buf:sub(nl + 1)
				local ok, msg = pcall(vim.json.decode, line)
				if ok and type(msg) == "table" then
					vim.schedule(function()
						on_message(s, msg)
					end)
				end
			end
		end,
		stderr = function(_, data)
			if data then
				s.stderr = (s.stderr .. data):sub(-2000)
			end
		end,
	}, function(res)
		vim.schedule(function()
			if server == s then
				server = nil
			end
			fail(s, ("`%s acp` exited with %d\n%s"):format(o.cmd, res.code, vim.trim(s.stderr)))
		end)
	end)
	request(s, "initialize", {
		protocolVersion = 1,
		clientCapabilities = { fs = { readTextFile = false, writeTextFile = false }, terminal = false },
	}, function(err)
		if err then
			fail(s, err.message)
			return
		end
		s.ready = true
		local waiting = s.waiting
		s.waiting = {}
		for _, cb in ipairs(waiting) do
			cb(s)
		end
	end)
	return s
end

local function with_server(cb)
	local s = server or start()
	if s.ready then
		cb(s)
	elseif s.failed then
		cb(nil, s.failed)
	else
		table.insert(s.waiting, cb)
	end
end

local function set_model(s, sid, session, cb)
	local model = config.options.gemini.model
	if not model then
		return cb()
	end
	for _, opt in ipairs(session.configOptions or {}) do
		if opt.id == "model" then
			for _, choice in ipairs(opt.options or {}) do
				if choice.value == model then
					return request(s, "session/set_config_option", { sessionId = sid, configId = "model", value = model }, cb)
				end
			end
		end
	end
	request(s, "session/set_model", { sessionId = sid, modelId = model }, cb)
end

function M.available()
	local cmd = config.options.gemini.cmd
	if vim.fn.executable(cmd) == 0 then
		vim.notify("cue: `" .. cmd .. "` not found in PATH", vim.log.levels.ERROR)
		return false
	end
	return true
end

function M.delete_sessions(ids, wait)
	if #ids == 0 then
		return
	end
	if server and server.ready then
		for _, id in ipairs(ids) do
			server.sessions[id] = nil
			request(server, "session/close", { sessionId = id })
		end
	end
	local args = { config.options.gemini.cmd, "conversations", "clean", "-y" }
	vim.list_extend(args, ids)
	local job = vim.system(args)
	if wait then
		job:wait(5000)
	end
end

function M.spawn(opts)
	local handle = {}
	local sid

	local function finish(err)
		if handle.done then
			return
		end
		handle.done = true
		if sid and server then
			server.sessions[sid] = nil
		end
		if opts.ephemeral and sid then
			M.delete_sessions({ sid })
		end
		opts.on_exit({ code = err and 1 or 0, stderr = err })
	end

	function handle:kill()
		if self.done then
			return
		end
		self.done = true
		if sid and server and server.ready then
			server.sessions[sid] = nil
			notify(server, "session/cancel", { sessionId = sid })
		end
		if opts.ephemeral and sid then
			M.delete_sessions({ sid })
		end
	end

	local function prompt(s)
		s.sessions[sid] = function(text)
			if not handle.done then
				opts.on_text(text)
			end
		end
		request(s, "session/prompt", {
			sessionId = sid,
			prompt = { { type = "text", text = opts.stdin } },
		}, function(err)
			finish(err and err.message or nil)
		end)
	end

	with_server(function(s, err)
		if err then
			return finish(err)
		end
		if handle.done then
			return
		end
		if opts.resume then
			sid = opts.resume
			return prompt(s)
		end
		request(s, "session/new", {
			cwd = workdir(),
			mcpServers = {},
			_meta = { antigravity = { systemPrompt = { append = opts.system_prompt } } },
		}, function(new_err, session)
			if new_err then
				return finish(new_err.message)
			end
			sid = session.sessionId
			if opts.on_init then
				opts.on_init(sid)
			end
			if handle.done then
				if opts.ephemeral then
					M.delete_sessions({ sid })
				end
				return
			end
			set_model(s, sid, session, function(model_err)
				if model_err then
					return finish(model_err.message)
				end
				if not handle.done then
					prompt(s)
				end
			end)
		end)
	end)

	return handle
end

return M
