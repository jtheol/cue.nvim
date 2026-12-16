local config = require("cue.config")

local M = {}

M.spinner_frames = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }

M.winhighlight =
	"Normal:CueNormal,NormalFloat:CueNormal,FloatBorder:CueBorder,FloatTitle:CueTitle,FloatFooter:CueFooter"

function M.spinner(on_frame)
	local frames = M.spinner_frames
	local i = 0
	local timer = vim.uv.new_timer()
	timer:start(
		0,
		80,
		vim.schedule_wrap(function()
			i = i % #frames + 1
			on_frame(frames[i])
		end)
	)
	return timer
end

function M.stop_timer(timer)
	timer:stop()
	timer:close()
end

function M.input(opts, on_submit)
	local win = opts.win or vim.api.nvim_get_current_win()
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
		title = opts.title,
		title_pos = "left",
		footer = opts.footer,
		footer_pos = "right",
	})
	vim.wo[iwin].wrap = true
	vim.wo[iwin].linebreak = true
	vim.wo[iwin].winhighlight = M.winhighlight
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
		local text = vim.trim(table.concat(vim.api.nvim_buf_get_lines(ibuf, 0, -1, false), "\n"))
		cancel()
		if text ~= "" then
			vim.schedule(function()
				on_submit(text)
			end)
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
			if vim.api.nvim_win_is_valid(iwin) then
				local h = vim.api.nvim_win_text_height(iwin, {}).all
				vim.api.nvim_win_set_config(iwin, { height = math.max(1, math.min(h, 10)) })
			end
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
	if opts.on_close then
		vim.api.nvim_create_autocmd("BufWipeout", {
			buffer = ibuf,
			once = true,
			callback = opts.on_close,
		})
	end
end

return M
