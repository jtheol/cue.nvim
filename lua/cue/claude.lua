local config = require("cue.config")

local M = {}

function M.available()
	local cmd = config.options.cmd
	if vim.fn.executable(cmd) == 0 then
		vim.notify("cue: `" .. cmd .. "` not found in PATH", vim.log.levels.ERROR)
		return false
	end
	return true
end

function M.delete_sessions(ids)
	local root = (vim.env.CLAUDE_CONFIG_DIR or (vim.env.HOME .. "/.claude")) .. "/projects"
	for _, id in ipairs(ids) do
		for _, file in ipairs(vim.fn.glob(root .. "/*/" .. id .. ".jsonl", false, true)) do
			os.remove(file)
		end
	end
end

function M.spawn(opts)
	local args = {
		config.options.cmd,
		"-p",
		"--output-format",
		"stream-json",
		"--verbose",
		"--include-partial-messages",
		"--system-prompt",
		opts.system_prompt,
		"--tools",
		"",
		"--strict-mcp-config",
		"--setting-sources",
		"",
	}
	if config.options.model then
		vim.list_extend(args, { "--model", config.options.model })
	end
	if opts.resume then
		vim.list_extend(args, { "--resume", opts.resume })
	end
	if opts.ephemeral then
		table.insert(args, "--no-session-persistence")
	end

	local pending = ""
	return vim.system(args, {
		stdin = opts.stdin,
		cwd = vim.fn.stdpath("cache"),
		stdout = function(_, data)
			if not data then
				return
			end
			pending = pending .. data
			while true do
				local nl = pending:find("\n", 1, true)
				if not nl then
					break
				end
				local line = pending:sub(1, nl - 1)
				pending = pending:sub(nl + 1)
				local ok, ev = pcall(vim.json.decode, line)
				if ok and type(ev) == "table" then
					local id = ev.session_id
					if id and ev.type == "system" and ev.subtype == "init" and opts.on_init then
						vim.schedule(function()
							opts.on_init(id)
						end)
					end
					local delta = ev.type == "stream_event" and ev.event and ev.event.delta
					if delta and delta.type == "text_delta" and delta.text then
						vim.schedule(function()
							opts.on_text(delta.text)
						end)
					elseif ev.type == "result" and ev.is_error then
						vim.schedule(function()
							opts.on_error(tostring(ev.result))
						end)
					end
				end
			end
		end,
	}, function(res)
		vim.schedule(function()
			opts.on_exit(res)
		end)
	end)
end

return M
