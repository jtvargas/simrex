enum SimrexLua {
    static let template = #"""
-- SimRex actions for Rex. Written by `simrex rex install`; do not edit, it is replaced on update.
local M = {}
M.bin = "@SIMREX_BIN@"   -- absolute path: actions run inside the Rex server, not in your shell
local SHELL, TERMINAL, LABEL = "com.superlogical.terminal.shell", "com.superlogical.terminal", "simrex:"
local DEFAULT_KEYS = {
  open     = "ctrl+p>s",        -- pick a simulator and open it beside this pane
  beside   = "ctrl+p>b",        -- open this project's default simulator, no picker
  services = "ctrl+p>v",        -- toggle the services view of the SimRex pane
  literal  = "ctrl+p>ctrl+p",   -- ctrl+p now starts a sequence, so this sends a real one
}
local function fail(message) error(message, 0) end
local function simrex(args, timeout)            -- runs the simrex CLI, returns its stdout
  local argv = { M.bin }
  for _, a in ipairs(args) do argv[#argv + 1] = a end
  local r, err = rex.exec(argv, { timeout = timeout or 10 })
  if r == nil then fail("simrex: " .. tostring(err)) end
  if not r.ok then fail((r.stderr ~= "" and r.stderr) or ("simrex exited " .. tostring(r.code))) end
  return r.stdout
end
local function blocks()
  local r, err = rex.session.list_blocks{}
  if r == nil then fail(err) end
  return r.blocks or {}
end
local function pane_for(name)                    -- the placed SimRex pane showing `name`, or nil
  for _, b in ipairs(blocks()) do
    if b.label == LABEL .. name and b.placement == "placed" then return b end
  end
end
local function nearest_pane(ctx)                 -- this pane if it is SimRex, else one in this window, else any
  local here, first, same_window
  local all = blocks()
  for _, b in ipairs(all) do
    if b.block_id == ctx.block_id then here = b end
  end
  for _, b in ipairs(all) do
    if b.placement == "placed" and type(b.label) == "string" and b.label:sub(1, #LABEL) == LABEL then
      if here and b.block_id == here.block_id then return b end
      if here and b.window_id == here.window_id then same_window = same_window or b end
      first = first or b
    end
  end
  return same_window or first
end
local function cwd_of(ctx)                       -- where the program in this pane is, so SimRex finds the project
  if not ctx.block_id then return nil end
  local p = rex.block.call(TERMINAL, "process", {})
  local proc = p and (p.foreground or p.child)
  return proc and proc.cwd or nil
end
local function open(ctx, name, opts)             -- name nil = the project's default simulator
  local focus = opts.focus
  if focus == nil then focus = (ctx.origin == "key" or ctx.origin == "palette") end
  if name then
    local existing = pane_for(name)
    if existing then
      if focus then rex.session.focus_block{ block_id = existing.block_id } end
      return { block_id = existing.block_id, reused = true }
    end
  end
  local command = { M.bin, "attach" }
  if name then command[#command + 1] = name end
  local r, err = rex.session.new_split{
    anchor_id = ctx.block_id, direction = "horizontal", side = "after",
    ratio     = opts.ratio or M.ratio,           -- the share kept by the pane you are in
    focus     = focus,
    layout    = rex.layout.block{
      flavor = SHELL, label = LABEL .. (name or "default"),
      options = { command = command, cwd = cwd_of(ctx) },
    },
  }
  if r == nil then fail(err) end
  return { block_id = r.block_ids[1], reused = false }
end
function M.setup(opts)
  opts = opts or {}
  M.ratio = opts.ratio or 0.62
  rex.action{
    name = "simrex_open", title = "SimRex: Open Simulator…", category = "SimRex",
    description = "Pick a simulator and open it in a pane beside this one.",
    keywords = "ios iphone simulator device boot",
    args = { sim = "string?", focus = "boolean?", ratio = "number?" },
    run = function(ctx, args)
      local name = args.sim
      if name == nil then
        local items = rex.json.decode(simrex({ "list", "--rex" }))
        if type(items) ~= "table" then fail("simrex list --rex did not print a JSON array") end
        local why, detail
        name, why, detail = rex.ui.pick{
          title = "Open simulator", placeholder = "Filter simulators, or type a new name",
          confirm = "Open", items = items, allow_other = true,
        }
        if name == nil then
          if why == "cancelled" then return end
          fail("simrex_open: " .. tostring(why) .. " " .. (detail or ""))
        end
        if type(name) == "table" then name = name.text end   -- typed text: a new simulator
      end
      return open(ctx, name, args)
    end,
  }
  rex.action{
    name = "simrex_beside", title = "SimRex: Open Beside This Pane", category = "SimRex",
    description = "Open this project's default simulator beside the pane you are in.",
    keywords = "ios iphone simulator split",
    args = { focus = "boolean?", ratio = "number?" },
    run = function(ctx, args) return open(ctx, nil, args) end,
  }
  rex.action{
    name = "simrex_services", title = "SimRex: Toggle Services View", category = "SimRex",
    description = "Show or hide the Apple services list in the SimRex pane.",
    keywords = "launchd daemons push icloud siri slim",
    args = { block = "string?" },
    run = function(ctx, args)
      local id = args.block
      if id == nil then
        local pane = nearest_pane(ctx)
        if pane == nil then fail("No SimRex pane is open in this session.") end
        id = pane.block_id
      end
      simrex({ "pane", "services", "--toggle", "--block", id }, 5)
      return { block_id = id }
    end,
  }
  -- Lets Rex run a pane's reported `simrex attach <id>` again after a restart (OSC 7577).
  rex.set("resume.trust.simrex", { command = { { "simrex", M.bin }, "attach", rex.match.name } })
  local keys = opts.keys
  if keys == false then return M end
  keys = keys or {}
  local function bind(which, action, args)
    local key = keys[which]
    if key == nil then key = DEFAULT_KEYS[which] end
    if key then rex.bind(key, action, args) end
  end
  bind("open", "simrex_open")
  bind("beside", "simrex_beside")
  bind("services", "simrex_services")
  bind("literal", "pane.send_key", { key = "ctrl+p" })
  return M
end
return M
"""#
}
