local M = {}

local function curl(server, path)
	local args = { "curl", "-sS", "-N", vim.trim(server.url):gsub("/+$", "") .. path }
	local keyfile
	if server.api_key then
		keyfile = vim.fn.tempname()
		vim.fn.writefile({ "Authorization: Bearer " .. server.api_key }, keyfile)
		vim.list_extend(args, { "-H", "@" .. keyfile })
	end
	return args, function()
		if keyfile then
			os.remove(keyfile)
		end
	end
end

function M.models(server)
	local args, cleanup = curl(server, "/models")
	local res = vim.system(args, { text = true }):wait(10000)
	cleanup()
	if res.code ~= 0 then
		return nil, vim.trim(res.stderr or "")
	end
	local ok, body = pcall(vim.json.decode, res.stdout or "")
	if not ok or type(body) ~= "table" or type(body.data) ~= "table" then
		local err = ok and type(body) == "table" and body.error
		return nil, type(err) == "table" and err.message or vim.trim(res.stdout or "")
	end
	return vim.tbl_map(function(m)
		return (m.id:gsub("^models/", ""))
	end, body.data)
end

local function think_filter()
	local buf, done = "", false
	return function(text)
		if done then
			return text
		end
		buf = buf .. text
		local s = buf:gsub("^%s+", "")
		if s == "" or ("<think>"):sub(1, #s) == s then
			return ""
		end
		if s:sub(1, 7) ~= "<think>" then
			done = true
			return buf
		end
		local close = s:find("</think>", 1, true)
		if not close then
			return ""
		end
		done = true
		return (s:sub(close + 8):gsub("^%s+", ""))
	end
end

function M.spawn(server, opts)
	local body = {
		stream = true,
		messages = {
			{ role = "system", content = opts.system_prompt },
			{ role = "user", content = opts.stdin },
		},
	}
	if server.model then
		body.model = server.model
	end
	local args, cleanup = curl(server, "/chat/completions")
	vim.list_extend(args, { "-H", "Content-Type: application/json", "--data-binary", "@-" })

	local pending, raw, filter = "", {}, think_filter()

	local function check_error(ev)
		if type(ev[1]) == "table" then
			ev = ev[1]
		end
		if not ev.error then
			return false
		end
		local msg = type(ev.error) == "table" and ev.error.message or ev.error
		vim.schedule(function()
			opts.on_error(tostring(msg))
		end)
		return true
	end

	local function on_line(line)
		local data = line:match("^data:%s*(.*)$")
		if not data then
			table.insert(raw, line)
			return
		end
		if data == "" or data == "[DONE]" then
			return
		end
		local ok, ev = pcall(vim.json.decode, data)
		if not ok or type(ev) ~= "table" or check_error(ev) then
			return
		end
		local choice = type(ev.choices) == "table" and ev.choices[1]
		local text = choice and type(choice.delta) == "table" and choice.delta.content
		if type(text) == "string" then
			text = filter(text)
			if text ~= "" then
				vim.schedule(function()
					opts.on_text(text)
				end)
			end
		end
	end

	return vim.system(args, {
		stdin = vim.json.encode(body),
		stdout = function(_, data)
			if not data then
				if pending ~= "" then
					on_line(pending)
				end
				local ok, ev = pcall(vim.json.decode, table.concat(raw, "\n"))
				if ok and type(ev) == "table" then
					check_error(ev)
				end
				return
			end
			pending = pending .. data
			while true do
				local nl = pending:find("\n", 1, true)
				if not nl then
					break
				end
				on_line((pending:sub(1, nl - 1):gsub("\r$", "")))
				pending = pending:sub(nl + 1)
			end
		end,
	}, function(res)
		cleanup()
		vim.schedule(function()
			opts.on_exit(res)
		end)
	end)
end

return M
