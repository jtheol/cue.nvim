local M = {}

local health = vim.health

local function check_neovim()
  if vim.fn.has("nvim-0.10") == 1 then
    health.ok("Neovim " .. tostring(vim.version()))
  else
    health.error("Neovim 0.10 or newer is required", { "Upgrade Neovim" })
  end
end

local function check_claude(cfg)
  if vim.fn.executable(cfg.cmd) == 0 then
    health.error(("`%s` not found in PATH"):format(cfg.cmd), {
      "Install Claude Code: https://claude.com/claude-code",
      "Or point `cmd` at the binary in cue's setup()",
    })
    return
  end

  local version = vim.system({ cfg.cmd, "--version" }, { text = true }):wait(10000)
  if version.code == 0 then
    health.ok(("`%s` %s"):format(cfg.cmd, vim.trim(version.stdout)))
  else
    health.error(("`%s --version` failed"):format(cfg.cmd), { vim.trim(version.stderr or "") })
    return
  end

  local res = vim.system({ cfg.cmd, "auth", "status" }, { text = true }):wait(15000)
  local ok, status = pcall(vim.json.decode, res.stdout or "")
  if res.code ~= 0 or not ok or type(status) ~= "table" then
    health.warn("Couldn't read sign-in status from `claude auth status`", {
      "Run `claude` in a terminal to check you're signed in",
    })
  elseif not status.loggedIn then
    health.error("Claude Code isn't signed in", { "Run `claude auth login` in a terminal" })
  elseif status.authMethod == "claude.ai" then
    local plan = status.subscriptionType and (" (" .. status.subscriptionType .. " plan)") or ""
    health.ok("Signed in with your Claude subscription" .. plan)
  else
    health.warn(("Signed in with `%s`, not a Claude subscription"):format(tostring(status.authMethod)), {
      "Explanations are billed to that account per use",
      "Run `claude auth login` to use your subscription instead",
    })
  end

  health.info("Model: " .. (cfg.model or "your Claude Code default"))
end

local function check_agy(cfg)
  local o = cfg.gemini
  if vim.fn.executable(o.cmd) == 0 then
    health.error(("`%s` not found in PATH"):format(o.cmd), {
      "Install the Antigravity CLI",
      "Or point `gemini.cmd` at the binary in cue's setup()",
    })
    return
  end
  local version = vim.system({ o.cmd, "--version" }, { text = true }):wait(10000)
  if version.code == 0 then
    health.ok(("`%s` %s"):format(o.cmd, vim.trim(version.stdout)))
  end
  local acp = vim.system({ o.cmd, "acp", "--help" }, { text = true }):wait(10000)
  if acp.code ~= 0 then
    health.error(("`%s acp` isn't available"):format(o.cmd), { ("Update with `%s update`"):format(o.cmd) })
    return
  end
  health.ok(("`%s acp` is available"):format(o.cmd))

  local res = vim.system({ o.cmd, "models" }, { text = true }):wait(20000)
  if res.code ~= 0 then
    health.error(("`%s models` failed"):format(o.cmd), {
      vim.trim((res.stderr or "") .. (res.stdout or "")),
      ("Run `%s` in a terminal to check you're signed in"):format(o.cmd),
    })
    return
  end
  local ids, names = {}, {}
  for line in res.stdout:gmatch("[^\n]+") do
    local id, name = line:match("^(%S+)\t(.+)$")
    if id then
      table.insert(ids, id)
      table.insert(names, name)
    end
  end
  health.ok(("Signed in: %d model(s) available"):format(#ids))
  if not o.model then
    health.info(("Model: your `%s` default"):format(o.cmd))
    return
  end
  local known = vim.tbl_contains(ids, o.model) or vim.tbl_contains(names, o.model)
  for _, id in ipairs(ids) do
    known = known or vim.startswith(id, o.model .. "-")
  end
  if known then
    health.ok("Model: " .. o.model)
  else
    health.warn(("Model `%s` isn't listed by `%s models`"):format(o.model, o.cmd), {
      "Available: " .. table.concat(ids, ", "),
    })
  end
end

local function check_http(cfg)
  local server = require("cue.llm").server()
  if vim.fn.executable("curl") == 0 then
    health.error("`curl` not found in PATH", { "Install curl" })
    return
  end
  local models, err = require("cue.http").models(server)
  if not models then
    health.error(("Couldn't reach %s at %s"):format(server.name, server.url), {
      err,
      "Start the server with `lms server start` or from LM Studio's Developer tab",
      "Or point `lmstudio.url` at it",
    })
    return
  end
  health.ok(("%s at %s: %d model(s) available"):format(server.name, server.url, #models))
  if not server.model then
    health.info("Model: whichever the server has loaded (set `lmstudio.model` to pick one)")
  elseif vim.tbl_contains(models, server.model) then
    health.ok("Model: " .. server.model)
  else
    health.warn(("Model `%s` isn't listed by %s"):format(server.model, server.name), {
      "Available: " .. table.concat(models, ", "),
    })
  end
end

local function check_treesitter()
  for _, lang in ipairs({ "markdown", "markdown_inline" }) do
    local ok, found = pcall(vim.treesitter.language.add, lang)
    if ok and found then
      health.ok(("Treesitter parser `%s` found"):format(lang))
    else
      health.warn(("Treesitter parser `%s` not found"):format(lang), {
        "Explanations will show without Markdown and code highlighting",
        ("Install it with `:TSInstall %s`"):format(lang),
      })
    end
  end
  health.info("Code blocks are highlighted with each language's own parser, when it's installed")

  if pcall(require, "render-markdown") then
    health.ok("render-markdown.nvim found (adds extra Markdown styling)")
  else
    health.info("Optional: render-markdown.nvim adds extra Markdown styling")
  end
end

local function check_cache(cfg)
  if not cfg.cache then
    health.info("Cache is off (`cache = false`)")
    return
  end
  local dir = require("cue.cache").dir()
  local files = vim.fn.glob(dir .. "/*.md", false, true)
  health.ok(("Cache is on: %d explanation(s) in %s"):format(#files, dir))
end

function M.check()
  local cfg = require("cue").config

  health.start("cue: Neovim")
  check_neovim()

  if cfg.provider == "claude" then
    health.start("cue: Claude Code")
    check_claude(cfg)
  elseif cfg.provider == "lmstudio" then
    health.start("cue: LM Studio")
    check_http(cfg)
  elseif cfg.provider == "gemini" then
    health.start("cue: Gemini (Antigravity CLI)")
    check_agy(cfg)
  else
    health.start("cue: provider")
    health.error(("Unknown provider %q"):format(tostring(cfg.provider)), { 'Use "claude", "lmstudio" or "gemini"' })
  end

  health.start("cue: highlighting")
  check_treesitter()

  health.start("cue: cache")
  check_cache(cfg)
end

return M
