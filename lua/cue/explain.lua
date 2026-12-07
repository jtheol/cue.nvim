local cache = require("cue.cache")
local llm = require("cue.llm")
local config = require("cue.config")
local ui = require("cue.ui")

local M = {}

local state = {
	win = nil,
	buf = nil,
	job = nil,
	timer = nil,
	session = nil,
	sessions = {},
	prompt = nil,
	answer = nil,
	cache_key = nil,
	asking = false,
}

local function is_open()
	return state.win ~= nil and vim.api.nvim_win_is_valid(state.win)
end

function M.sessions()
	return state.sessions
end

local function stop_spinner()
	if state.timer then
		ui.stop_timer(state.timer)
		state.timer = nil
	end
end

function M.close()
	if state.job then
		pcall(function()
			state.job:kill(15)
		end)
		state.job = nil
	end
	stop_spinner()
	if is_open() then
		vim.api.nvim_win_close(state.win, true)
	end
	local ids = state.sessions
	vim.defer_fn(function()
		llm.delete_sessions(ids)
	end, 500)
	state.win, state.buf, state.session, state.sessions = nil, nil, nil, {}
	state.prompt, state.answer, state.cache_key, state.asking = nil, nil, nil, false
end

local function get_selection()
	local mode = vim.fn.mode()
	local vpos, cpos
	if mode:match("^[vV\22]") then
		vpos, cpos = vim.fn.getpos("v"), vim.fn.getpos(".")
	else
		mode = vim.fn.visualmode()
		vpos, cpos = vim.fn.getpos("'<"), vim.fn.getpos("'>")
	end
	local lines = vim.fn.getregion(vpos, cpos, { type = mode })
	local srow, erow = math.min(vpos[2], cpos[2]), math.max(vpos[2], cpos[2])
	return table.concat(lines, "\n"), srow, erow
end

local function build_prompt(code, srow, erow)
	local buf = vim.api.nvim_get_current_buf()
	local n = config.options.context_lines
	local total = vim.api.nvim_buf_line_count(buf)
	local before = vim.api.nvim_buf_get_lines(buf, math.max(0, srow - 1 - n), srow - 1, false)
	local after = vim.api.nvim_buf_get_lines(buf, erow, math.min(total, erow + n), false)
	local ft = vim.bo[buf].filetype
	local name = vim.fn.expand("%:t")

	return table.concat({
		("File: %s (%s), lines %d-%d"):format(name ~= "" and name or "[No Name]", ft, srow, erow),
		"",
		"Surrounding context (for reference only):",
		"```" .. ft,
		table.concat(before, "\n"),
		"<<< SELECTION >>>",
		table.concat(after, "\n"),
		"```",
		"",
		"Explain this selection:",
		"```" .. ft,
		code,
		"```",
	}, "\n")
end

local function cache_key(code)
	return vim.fn.sha256(table.concat({
		vim.bo.filetype,
		llm.id(),
		config.options.system_prompt,
		code,
	}, "\0"))
end

local function win_opts(srow, erow, height)
	local cfg = config.options
	local width = math.min(cfg.width, vim.o.columns - 4)
	local win = vim.api.nvim_get_current_win()
	local top = vim.fn.screenpos(win, srow, 1).row
	local bottom = vim.fn.screenpos(win, erow, 1).row
	if top == 0 then
		top = vim.fn.screenrow()
	end
	if bottom == 0 then
		bottom = vim.fn.screenrow()
	end

	local longest = 0
	for _, l in ipairs(vim.api.nvim_buf_get_lines(0, srow - 1, erow, false)) do
		longest = math.max(longest, vim.fn.strdisplaywidth(l))
	end
	local wininfo = vim.fn.getwininfo(win)[1]
	local right_col = wininfo.wincol + wininfo.textoff + longest + 2

	local row, col
	if right_col + width + 2 <= vim.o.columns then
		row, col = top - 1, right_col
	elseif bottom + height + 2 <= vim.o.lines - 2 then
		row, col = bottom, wininfo.wincol + wininfo.textoff
	else
		row, col = math.max(0, top - height - 3), wininfo.wincol + wininfo.textoff
	end
	row = math.max(0, math.min(row, vim.o.lines - height - 4))
	col = math.max(0, math.min(col, vim.o.columns - width - 2))

	return {
		relative = "editor",
		row = row,
		col = col,
		width = width,
		height = height,
		style = "minimal",
		border = cfg.border,
		title = " cue ",
		title_pos = "left",
		footer = " q close ",
		footer_pos = "right",
	}
end

local function resize()
	if not is_open() then
		return
	end
	local h = vim.api.nvim_win_text_height(state.win, {}).all
	h = math.max(1, math.min(h, config.options.max_height, vim.o.lines - 4))
	if h ~= vim.api.nvim_win_get_height(state.win) then
		vim.api.nvim_win_set_config(state.win, { height = h })
	end
end

local function append(text)
	local buf = state.buf
	if not (buf and vim.api.nvim_buf_is_valid(buf)) then
		return
	end
	local last = vim.api.nvim_buf_line_count(buf)
	local tail = vim.api.nvim_buf_get_lines(buf, last - 1, last, false)[1] or ""
	local parts = vim.split(tail .. text, "\n", { plain = true })
	vim.bo[buf].modifiable = true
	vim.api.nvim_buf_set_lines(buf, last - 1, last, false, parts)
	vim.bo[buf].modifiable = false
	resize()
	if is_open() then
		vim.api.nvim_win_set_cursor(state.win, { vim.api.nvim_buf_line_count(buf), 0 })
	end
end

local function set_lines(lines)
	vim.bo[state.buf].modifiable = true
	vim.api.nvim_buf_set_lines(state.buf, 0, -1, false, lines)
	vim.bo[state.buf].modifiable = false
	resize()
end

local function set_chrome(title, footer)
	if is_open() then
		vim.api.nvim_win_set_config(state.win, {
			title = title,
			title_pos = "left",
			footer = footer,
			footer_pos = "right",
		})
	end
end

local function idle_chrome(cached)
	set_chrome(" cue ", cached and " cached · r refresh · f ask · q close " or " f ask · q close ")
end

local function start_spinner()
	state.timer = ui.spinner(function(frame)
		set_chrome((" cue %s "):format(frame), " q close ")
	end)
end

local function open_window(srow, erow)
	state.buf = vim.api.nvim_create_buf(false, true)
	vim.bo[state.buf].filetype = "markdown"
	vim.bo[state.buf].bufhidden = "wipe"
	vim.bo[state.buf].modifiable = false
	state.win = vim.api.nvim_open_win(state.buf, true, win_opts(srow, erow, 1))
	vim.wo[state.win].wrap = true
	vim.wo[state.win].linebreak = true
	vim.wo[state.win].conceallevel = 2
	vim.wo[state.win].winhighlight = ui.winhighlight
	pcall(vim.treesitter.start, state.buf, "markdown")

	local map = function(lhs, fn)
		vim.keymap.set("n", lhs, fn, { buffer = state.buf, nowait = true, silent = true })
	end
	map("q", M.close)
	map("<Esc>", M.close)
	map("f", M.follow_up)
	map("r", M.refresh)
	vim.api.nvim_create_autocmd("WinLeave", {
		buffer = state.buf,
		callback = function()
			vim.schedule(function()
				if not state.asking then
					M.close()
				end
			end)
		end,
	})
end

local function run(stdin, resume, on_done)
	start_spinner()
	local chunks, failed = {}, false
	local job
	job = llm.spawn({
		stdin = stdin,
		system_prompt = config.options.system_prompt,
		resume = resume,
		on_init = function(id)
			if state.job == job then
				state.session = id
				if not vim.tbl_contains(state.sessions, id) then
					table.insert(state.sessions, id)
				end
			end
		end,
		on_text = function(text)
			table.insert(chunks, text)
			if state.job == job then
				append(text)
			end
		end,
		on_error = function(msg)
			failed = true
			if state.job == job then
				append("\n**Error:** " .. msg)
			end
		end,
		on_exit = function(res)
			if state.job ~= job then
				return
			end
			state.job = nil
			stop_spinner()
			if res.code ~= 0 and #chunks == 0 then
				append(("**Request failed (exit %d)**\n%s"):format(res.code, res.stderr or ""))
			end
			on_done(res.code == 0 and not failed and #chunks > 0, table.concat(chunks))
		end,
	})
	state.job = job
end

local function ask(stdin)
	run(stdin, nil, function(ok, text)
		if ok then
			state.answer = text
			if config.options.cache and state.cache_key then
				cache.write(state.cache_key, text)
			end
		end
		idle_chrome(false)
	end)
end

function M.follow_up()
	if not is_open() or state.job then
		return
	end
	state.asking = true
	vim.ui.input({ prompt = "Ask cue: " }, function(question)
		state.asking = false
		if not is_open() then
			return
		end
		vim.api.nvim_set_current_win(state.win)
		if not question or vim.trim(question) == "" then
			return
		end
		append("\n\n---\n\n**You:** " .. question .. "\n\n")

		local stdin, resume = question, state.session
		if not resume then
			stdin = table.concat({
				state.prompt,
				"",
				"You already explained it like this:",
				state.answer or "",
				"",
				"Follow-up question: " .. question,
			}, "\n")
		end
		run(stdin, resume, function(ok, text)
			if ok and not resume then
				state.answer = ("%s\n\nFollow-up question: %s\n\n%s"):format(state.answer or "", question, text)
			end
			idle_chrome(false)
		end)
	end)
end

function M.refresh()
	if not is_open() or state.job or not state.prompt then
		return
	end
	set_lines({ "" })
	ask(state.prompt)
end

function M.explain()
	if not llm.available() then
		return
	end
	M.close()

	local code, srow, erow = get_selection()
	local prompt = build_prompt(code, srow, erow)
	local key = cache_key(code)
	vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "nx", false)

	open_window(srow, erow)
	state.prompt, state.cache_key = prompt, key

	local cached = config.options.cache and cache.read(key)
	if cached then
		state.answer = cached
		set_lines(vim.split(cached, "\n", { plain = true }))
		idle_chrome(true)
		return
	end
	ask(prompt)
end

return M
