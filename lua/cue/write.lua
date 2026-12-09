local llm = require("cue.llm")
local config = require("cue.config")
local ui = require("cue.ui")

local M = {}

local ns = vim.api.nvim_create_namespace("cue_write")
local writing = nil

local function is_blank(buf, row)
	return vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1]:match("^%s*$") ~= nil
end

local function get_lines(buf, first, last)
	return table.concat(vim.api.nvim_buf_get_lines(buf, first, last, false), "\n")
end

local function build_prompt(buf, t, request)
	local n = config.options.write_context_lines
	local total = vim.api.nvim_buf_line_count(buf)
	local ft = vim.bo[buf].filetype
	local name = vim.api.nvim_buf_get_name(buf)
	name = name ~= "" and vim.fn.fnamemodify(name, ":t") or "[No Name]"

	if t.selected then
		return table.concat({
			("File: %s (%s), selected lines %d-%d"):format(name, ft, t.first + 1, t.last + 1),
			"",
			"```" .. ft,
			get_lines(buf, math.max(0, t.first - n), t.first),
			"<<< SELECTION START >>>",
			get_lines(buf, t.first, t.last + 1),
			"<<< SELECTION END >>>",
			get_lines(buf, t.last + 1, math.min(total, t.last + 1 + n)),
			"```",
			"",
			"Decide from the request whether to rewrite the selected lines or add new code after them:",
			"- <<<REPLACE>>>: the request changes the selection (fix, refactor, rename, rewrite, convert, document,",
			"  add error handling, etc.). Your code replaces the whole selection, so include every selected line you keep.",
			"- <<<INSERT>>>: the request asks for separate new code. Your code goes after the selection, which stays as is.",
			"The very first line of your output must be exactly <<<REPLACE>>> or <<<INSERT>>>, then the code.",
			"",
			"Write the code for this request:",
			request,
		}, "\n")
	end

	local row = t.first
	local last_before = is_blank(buf, row) and row or row + 1
	local before = vim.api.nvim_buf_get_lines(buf, math.max(0, last_before - n), last_before, false)
	local after = vim.api.nvim_buf_get_lines(buf, row + 1, math.min(total, row + 1 + n), false)

	return table.concat({
		("File: %s (%s), writing at line %d"):format(name, ft, row + 1),
		"",
		"```" .. ft,
		table.concat(before, "\n"),
		"<<< WRITE HERE >>>",
		table.concat(after, "\n"),
		"```",
		"",
		"Write the code for this request:",
		request,
	}, "\n")
end

function M.stop()
	local w = writing
	if not w then
		return
	end
	writing = nil
	pcall(function()
		w.job:kill(15)
	end)
	ui.stop_timer(w.timer)
	if vim.api.nvim_buf_is_valid(w.buf) then
		pcall(vim.api.nvim_buf_del_extmark, w.buf, ns, w.mark)
		if w.start_mark then
			pcall(vim.api.nvim_buf_del_extmark, w.buf, ns, w.start_mark)
		end
		pcall(vim.keymap.del, "n", "<C-c>", { buffer = w.buf })
	end
end

local function mark_row(w, mark)
	return vim.api.nvim_buf_get_extmark_by_id(w.buf, ns, mark, {})[1]
end

local function insert_line(w, line)
	if not vim.api.nvim_buf_is_valid(w.buf) then
		return
	end
	local row = mark_row(w, w.mark)
	if not row then
		return
	end
	local first, last = row + 1, row + 1
	if w.replace > 0 then
		first, last, w.replace = row, row + w.replace, 0
	end
	vim.api.nvim_buf_call(w.buf, function()
		if w.inserted then
			pcall(vim.cmd.undojoin)
		end
		vim.api.nvim_buf_set_lines(w.buf, first, last, false, { line })
	end)
	w.inserted = true
	vim.api.nvim_buf_set_extmark(w.buf, ns, first, 0, { id = w.mark, virt_text = w.virt_text })
end

local function decide(w, replace)
	local first, last = mark_row(w, w.start_mark), mark_row(w, w.mark)
	if replace and first and last then
		pcall(vim.api.nvim_buf_del_extmark, w.buf, ns, w.mark)
		w.mark, w.replace = w.start_mark, last - first + 1
	else
		pcall(vim.api.nvim_buf_del_extmark, w.buf, ns, w.start_mark)
	end
	w.start_mark = nil
end

local LOOKAHEAD = 5

local function directive_of(line)
	local word = (line:match("^%s*<*%s*(%a+)%s*>*%s*$") or ""):upper()
	return (word == "REPLACE" or word == "INSERT") and word or nil
end

local on_line

local function flush_undecided(w)
	local lines = w.undecided
	w.undecided = nil
	decide(w, false)
	for _, line in ipairs(lines) do
		on_line(w, line)
	end
end

function on_line(w, line)
	if w.start_mark then
		local directive = directive_of(line)
		if directive then
			w.undecided = nil
			decide(w, directive == "REPLACE")
			return
		end
		table.insert(w.undecided, line)
		if not line:match("^%s*$") then
			w.seen = w.seen + 1
		end
		if w.seen >= LOOKAHEAD then
			flush_undecided(w)
		end
		return
	end
	if w.fenced then
		return
	end
	if line:match("^%s*```") then
		w.fenced = w.inserted
		return
	end
	if line:match("^%s*$") then
		if w.inserted then
			table.insert(w.held, line)
		end
		return
	end
	for _, held in ipairs(w.held) do
		insert_line(w, held)
	end
	w.held = {}
	insert_line(w, line)
end

local function start(buf, t, request)
	local w = {
		buf = buf,
		replace = 0,
		mark = vim.api.nvim_buf_set_extmark(buf, ns, t.last, 0, {}),
		held = {},
		pending = "",
		failed = false,
		inserted = false,
		fenced = false,
	}
	if t.selected then
		w.start_mark = vim.api.nvim_buf_set_extmark(buf, ns, t.first, 0, {})
		w.undecided, w.seen = {}, 0
	elseif is_blank(buf, t.first) then
		w.replace = 1
	end
	writing = w

	w.timer = ui.spinner(function(frame)
		if writing ~= w or not vim.api.nvim_buf_is_valid(buf) then
			return
		end
		w.virt_text = { { (" %s cue writing · <C-c> stop"):format(frame), "Comment" } }
		local pos = vim.api.nvim_buf_get_extmark_by_id(buf, ns, w.mark, {})
		if pos[1] then
			vim.api.nvim_buf_set_extmark(buf, ns, pos[1], 0, { id = w.mark, virt_text = w.virt_text })
		end
	end)
	vim.keymap.set("n", "<C-c>", M.stop, { buffer = buf, nowait = true, desc = "Stop cue writing" })

	w.job = llm.spawn({
		stdin = build_prompt(buf, t, request),
		system_prompt = config.options.write_prompt,
		ephemeral = true,
		on_text = function(text)
			if writing ~= w then
				return
			end
			local parts = vim.split(w.pending .. text, "\n", { plain = true })
			w.pending = table.remove(parts)
			for _, line in ipairs(parts) do
				on_line(w, line)
			end
		end,
		on_error = function(msg)
			if writing == w then
				w.failed = true
				vim.notify("cue: " .. msg, vim.log.levels.ERROR)
			end
		end,
		on_exit = function(res)
			if writing ~= w then
				return
			end
			if w.pending ~= "" then
				on_line(w, w.pending)
			end
			if w.start_mark then
				flush_undecided(w)
			end
			M.stop()
			if res.code ~= 0 and not w.failed then
				vim.notify(("cue: request failed (exit %d)\n%s"):format(res.code, res.stderr or ""), vim.log.levels.ERROR)
			elseif not w.inserted and not w.failed then
				vim.notify("cue: the model didn't write any code", vim.log.levels.WARN)
			end
		end,
	})
end

function M.write(range)
	if not llm.available() then
		return
	end
	if writing then
		vim.notify("cue: already writing (<C-c> to stop)", vim.log.levels.WARN)
		return
	end
	local buf, win = vim.api.nvim_get_current_buf(), vim.api.nvim_get_current_win()
	if not vim.bo[buf].modifiable then
		vim.notify("cue: buffer isn't modifiable", vim.log.levels.ERROR)
		return
	end
	if not range and vim.fn.mode():match("^[vV\22]") then
		range = { vim.fn.line("v"), vim.fn.line(".") }
		vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "nx", false)
	end
	local t
	if range then
		local a, b = range[1] - 1, range[2] - 1
		t = { first = math.min(a, b), last = math.max(a, b), selected = true }
	else
		local row = vim.api.nvim_win_get_cursor(win)[1] - 1
		t = { first = row, last = row }
	end
	local title = t.selected and (" cue write · lines %d-%d "):format(t.first + 1, t.last + 1) or " cue write "

	local ibuf = vim.api.nvim_create_buf(false, true)
	vim.bo[ibuf].bufhidden = "wipe"
	local iwin = vim.api.nvim_open_win(ibuf, true, {
		relative = "cursor",
		row = 1,
		col = 0,
		width = math.min(config.options.width, vim.o.columns - 4),
		height = 1,
		style = "minimal",
		border = config.options.border,
		title = title,
		title_pos = "left",
		footer = " ⏎ write · <C-c> cancel ",
		footer_pos = "right",
	})
	vim.wo[iwin].wrap = true
	vim.wo[iwin].linebreak = true
	vim.wo[iwin].winhighlight = ui.winhighlight
	vim.cmd.startinsert()

	local function cancel()
		vim.cmd.stopinsert()
		if vim.api.nvim_win_is_valid(iwin) then
			vim.api.nvim_win_close(iwin, true)
		end
		if vim.api.nvim_win_is_valid(win) then
			vim.api.nvim_set_current_win(win)
		end
	end
	local function submit()
		local request = vim.trim(table.concat(vim.api.nvim_buf_get_lines(ibuf, 0, -1, false), "\n"))
		cancel()
		if request ~= "" and vim.api.nvim_buf_is_valid(buf) and t.last < vim.api.nvim_buf_line_count(buf) then
			start(buf, t, request)
		end
	end

	local map = function(mode, lhs, rhs)
		vim.keymap.set(mode, lhs, rhs, { buffer = ibuf, nowait = true, silent = true })
	end
	map({ "i", "n" }, "<CR>", submit)
	map({ "i", "n" }, "<C-c>", cancel)
	map("n", "q", cancel)
	map("n", "<Esc>", cancel)
	map("i", "<S-CR>", "<C-j>")
	vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
		buffer = ibuf,
		callback = function()
			local h = vim.api.nvim_win_text_height(iwin, {}).all
			vim.api.nvim_win_set_config(iwin, { height = math.max(1, math.min(h, 10)) })
		end,
	})
	vim.api.nvim_create_autocmd("WinLeave", {
		buffer = ibuf,
		once = true,
		callback = function()
			vim.schedule(function()
				if vim.api.nvim_win_is_valid(iwin) then
					vim.api.nvim_win_close(iwin, true)
				end
			end)
		end,
	})
end

return M
