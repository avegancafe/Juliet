-- Rex configuration, migrated from Ghostty (~/.config/ghostty/config).
-- Every other Ghostty keybinding is either already a Rex default or has no Rex
-- counterpart.

-- fixme (Juliet bin/fixme): like Ghostty's super+ctrl+shift+f, jump to the
-- start of the line (ctrl+a, written \1 since Rex's Lua 5.1 has no \x
-- escapes), type `fixme ` before any note already typed, and run it. Press it
-- at a shell prompt. fixme captures this block's scrollback itself (rex
-- capture) and opens Claude in a split to the right, so unlike Ghostty no
-- --scrollback file is needed.
rex.bind("cmd+ctrl+shift+f", function(ctx, ev)
  rex.block.call("com.superlogical.terminal", "write", {
    block_id = ctx and ctx.block_id or nil,
    data = "\1fixme \r",
  })
  return true
end)
