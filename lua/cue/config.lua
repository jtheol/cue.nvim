local M = {}

M.options = {
	provider = "claude",
	cmd = "claude",
	model = "opus",
	lmstudio = {
		url = "http://localhost:1234/v1",
		model = false,
		api_key = false,
	},
	gemini = {
		cmd = "agy",
		model = "gemini-4-neon",
	},
	context_lines = 40,
	width = 72,
	max_height = 30,
	border = "rounded",
	cache = true,
	highlights = {
		CueNormal = { link = "NormalFloat" },
		CueBorder = { link = "FloatBorder" },
		CueTitle = { link = "FloatTitle" },
		CueFooter = { link = "FloatFooter" },
	},
	system_prompt = [[Explain the selected text. Be plain, direct, and concise.
Format:
- One sentence: what the code does (and its purpose, if clear from context).
- 2–4 short bullets: walk through the execution steps in order, putting variable, function, and type names in `backticks`.
- Optional: one `Note:` line if there is a non-obvious language idiom, edge case, or bug.
- Optional: a 1–3 line fenced code block with a language tag, only if a concrete example makes the behavior clearer.

Rules:
- Use Markdown.
- Do not include a preamble and do not repeat the input code.
- Stay under 150 words unless the code is genuinely complex.
- For follow-up questions, answer only what was asked using the same concise style (skip the template above).]],
	ask_prompt = [[Answer the user's question about the selected text. Be plain, direct, and concise.

Rules:
- Use Markdown.
- Put variable, function, and type names in `backticks`.
- Do not include a preamble and do not repeat the input code.
- Answer only what was asked; stay concise unless the question needs more detail.]],
	write_context_lines = 200,
	write_prompt = [[You write code that is inserted directly into a file, at the <<< WRITE HERE >>> marker or in place of or after the selected lines.

Rules:
- Output only the code to insert. No Markdown fences, no explanations, no preamble.
- Write complete lines, each with the indentation it needs at the marker's position.
- Match the file's language, style, naming and conventions.
- Don't repeat code that is already before or after the marker.
- Add comments only where the code isn't obvious.]],
}

function M.setup(opts)
	opts = opts or {}
	local hls = vim.tbl_extend("force", M.options.highlights, opts.highlights or {})
	M.options = vim.tbl_deep_extend("force", M.options, opts)
	M.options.highlights = hls
end

return M
