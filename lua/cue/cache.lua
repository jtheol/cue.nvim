local M = {}

function M.dir()
	return vim.fn.stdpath("cache") .. "/cue"
end

local function path(key)
	return M.dir() .. "/" .. key .. ".md"
end

function M.read(key)
	local f = io.open(path(key), "r")
	if not f then
		return nil
	end
	local text = f:read("*a")
	f:close()
	return text ~= "" and text or nil
end

function M.write(key, text)
	vim.fn.mkdir(M.dir(), "p")
	local f = io.open(path(key), "w")
	if f then
		f:write(text)
		f:close()
	end
end

function M.clear()
	vim.fn.delete(M.dir(), "rf")
end

return M
