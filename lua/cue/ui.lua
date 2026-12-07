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

return M
