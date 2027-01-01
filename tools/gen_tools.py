# Generates the tools_list() function of src/mcp_server.goose from a table:
#   python3 tools/gen_tools.py > tools_fn.goose, then put it in place of the old tools_list().
import json, sys
C = 'Common (arcl). '
M = 'Machine-specific (x68k). '
I = {'type': 'integer'}
S = {'type': 'string'}
B = {'type': 'boolean'}
ADDR = {'type': ['integer', 'string'], 'description': 'JSON integer, or hex string with 0x, $ or a trailing h; a bare string is refused'}
def obj(props=None, required=None, extra=None):
    o = {'type': 'object', 'properties': props or {}}
    if required: o['required'] = required
    if extra: o.update(extra)
    return o
FR = lambda lo, hi, d=None: dict({'type': 'integer', 'minimum': lo, 'maximum': hi}, **({'description': d} if d else {}))
T = {}
T['control'] = [
 ('arcl_run', C + 'Advance by frames (default 1) and stay paused. Reply: frames_used and stop_reason (frames, breakpoint, text_match). until_break (default false, needs L2) stops when an arcl_breakpoint entry fires: exec before the instruction at its address, read/write/access after the instruction (or DMA) that touched its range; the reply then has break {id,type,pc,address,size,value,is_write,description}. Without until_break a hit does not stop the run. text_match (needs L1) stops when that text newly appears on the console after the call (text already on screen does not match).',
  obj({'frames': FR(1, 36000), 'until_break': B, 'text_match': S})),
 ('arcl_pause', C + 'Pause continuous emulation (started by arcl_resume).', obj()),
 ('arcl_resume', C + 'Run the machine continuously in real time until arcl_pause or a tool that advances frames.', obj()),
 ('arcl_status', C + 'Machine status: arcl_spec, server, layers, fps (of the real machine), screen {width,height}, features, cpu and state_dir, plus the common fields.', obj()),
 ('arcl_reset', C + 'Reset the X68000 (CPU and devices). The machine stays paused.', obj()),
 ('arcl_save_state', C + 'Save the whole machine. slot is a name ([A-Za-z0-9_-], 1-64 chars) stored as <slot>.x68s in the server state folder (--arcl-state-dir, default arcl-state beside the executable); it survives the process and the same name is overwritten. Or give path (a host file) instead of slot. Reply: slot and path. The old integer slots 0-9 are read as the names "0".."9"; with no argument the name is "0".',
  obj({'slot': {'type': 'string', 'pattern': '^[A-Za-z0-9_-]{1,64}$'}, 'path': S})),
 ('arcl_load_state', C + 'Restore a state saved by arcl_save_state: slot (a name) or path, as there. Reply: slot and path. A missing slot is not_found.',
  obj({'slot': {'type': 'string', 'pattern': '^[A-Za-z0-9_-]{1,64}$'}, 'path': S})),
]
T['l0'] = [
 ('arcl_screenshot', C + 'The current frame as an MCP image block (PNG; inline, default true; inline false leaves it out), optionally cropped to x/y/w/h, scaled by an integer factor (nearest neighbour), with magenta gridlines every grid source dots (true = 8; needs scale>=2); path also writes a file (PNG if it ends in .png, otherwise BMP). Payload: source_width source_height x y w h scale width height (+path). Works right after arcl_load_state. Does not advance the machine.',
  obj({'x': {'type': 'integer', 'minimum': 0}, 'y': {'type': 'integer', 'minimum': 0}, 'w': {'type': 'integer', 'minimum': 1}, 'h': {'type': 'integer', 'minimum': 1}, 'scale': FR(1, 16), 'grid': {'type': ['integer', 'boolean'], 'minimum': 0}, 'path': S, 'inline': B})),
 ('arcl_key', C + 'Press, release or tap one keyboard key. Key names are case-insensitive and replies use lower case: a-z 0-9 return(enter) space escape(esc) backspace(bs) tab shift ctrl up down left right home insert(ins) delete(del) f1-f10 minus caret(equal) backslash(yen) at leftbracket rightbracket semicolon colon comma period slash underscore, and the X68000 keys kana xf1-xf5 undo help rollup rolldown clr opt1 opt2 romaji code caps hiragana zenkaku break copy. tap holds the key for exactly frames frames (default 1), then releases it; frames_used == frames.',
  obj({'key': S, 'action': {'type': 'string', 'enum': ['press', 'release', 'tap']}, 'frames': FR(1, 3600)}, ['key', 'action'])),
 ('arcl_type', C + 'Type text (ASCII) key by key, each held frames frames (default 2). Characters with no key are skipped. Reply: typed, dropped (character counts) and frames_used.',
  obj({'text': S, 'frames': FR(1, 3600)}, ['text'])),
 ('arcl_clear_input', C + 'Release every held key, joypad button and mouse button, and drop any undelivered mouse motion. Does not advance the machine.', obj()),
 ('arcl_joypad', C + 'Press, release or tap a joypad button on port 0 or 1 (0-based, default 0). Buttons: up down left right a b (trg1/trg2 are aliases of a/b). tap holds it for exactly frames frames (default 1).',
  obj({'port': FR(0, 1), 'button': {'type': 'string', 'enum': ['up', 'down', 'left', 'right', 'a', 'b']}, 'action': {'type': 'string', 'enum': ['press', 'release', 'tap']}, 'frames': FR(1, 3600)}, ['button', 'action'])),
 ('arcl_mouse', C + 'Mouse. move adds dx, dy (right and down are positive) and does not advance time; press/release holds or releases button (left/right, default left); tap presses, advances frames frames (default 1) and releases. The motion reaches the program the next time it reads the mouse.',
  obj({'action': {'type': 'string', 'enum': ['move', 'press', 'release', 'tap']}, 'dx': I, 'dy': I, 'button': {'type': 'string', 'enum': ['left', 'right']}, 'frames': FR(1, 3600)}, ['action'])),
 ('arcl_input_state', C + 'Held keys (keys, canonical names), held joypad buttons (joypad, a list of {port, button}) and the mouse buttons and undelivered motion (mouse). Does not advance the machine.', obj()),
 ('arcl_input_macro', C + 'Run up to 16 steps in order, each {"tool": "arcl_key", "args": {...}} with args as the single tool takes them. Step tools: arcl_key arcl_type arcl_mouse arcl_joypad arcl_clear_input arcl_run arcl_screenshot arcl_console_read arcl_input_state. At most 10000 frames in all. Every step is checked before any runs. Reply: steps_completed, frames_used (total), results (each step reply); on failure also failed_step (0-based) and error.',
  obj({'steps': {'type': 'array', 'maxItems': 16, 'items': {'type': 'object', 'properties': {'tool': S, 'args': {'type': 'object'}}, 'required': ['tool']}}}, ['steps'])),
 ('arcl_audio_record', C + 'Record the sound output (44100 Hz stereo s16) while advancing frames frames (1-3600). Reply: frames_used peak rms silent first_sound_sample (null when silent) rate samples, and path when path is given (WAV).',
  obj({'frames': FR(1, 3600), 'path': S})),
]
T['l1'] = [
 ('arcl_console_read', C + 'Read the visible text screen (TVRAM decoded with the CG ROM font). Reply: lines (one string per row), text (the rows joined by newlines), cols, rows.', obj()),
 ('arcl_mount', C + 'Insert (path) or eject the floppy disk image in the second drive.', obj({'action': {'type': 'string', 'enum': ['insert', 'eject']}, 'path': S}, ['action'])),
 ('arcl_command', C + 'Type a command line, press Return and wait (up to 6000 frames) for the Human68k prompt to come back.', obj({'command': S}, ['command'])),
 ('arcl_host_dir', C + 'List a host directory (no .. allowed).', obj({'path': S}, ['path'])),
]
T['l2'] = [
 ('arcl_registers', C + 'Read the CPU registers (d0-d7 a0-a7 pc sr sp usp ssp) as 0x hex strings.', obj()),
 ('arcl_read_mem', C + 'Read length bytes (default 16, max 65536) from address. Reply: address and data (lower-case hex).', obj({'address': ADDR, 'length': FR(1, 65536)}, ['address'])),
 ('arcl_step', C + 'Execute one CPU instruction (stop_reason step). Does not count as a frame.', obj()),
 ('arcl_disasm', C + 'Disassemble count (default 8, max 256) instructions from address (default PC). Each entry of instructions has address, bytes, text and length; the first is also given at the top level. Does not advance the machine.', obj({'address': ADDR, 'count': FR(1, 256)})),
 ('arcl_breakpoint', C + 'add/remove/clear/list up to 8 breakpoints and memory watchpoints. add takes type exec/read/write/access, address and length (default 1) and returns id; remove takes id; list returns breakpoints. They stop only arcl_run with until_break and x68k_run_ahead.',
  obj({'action': {'type': 'string', 'enum': ['add', 'remove', 'clear', 'list']}, 'type': {'type': 'string', 'enum': ['exec', 'read', 'write', 'access']}, 'address': ADDR, 'length': {'type': 'integer', 'minimum': 1}, 'id': I}, ['action'])),
 ('arcl_write_mem', C + 'Write data (lower-case hex bytes, e.g. "deadbeef") to memory at address.', obj({'address': ADDR, 'data': S}, ['address', 'data'])),
 ('arcl_write_registers', C + 'Set CPU registers by name (d0-d7, a0-a7, pc, sr, sp, usp, ssp); values are integers or 0x hex strings.', obj({}, None, {'additionalProperties': ADDR})),
 ('arcl_stack', C + 'Read count (default 16) long words at the stack pointer.', obj({'count': FR(1, 256)})),
 ('x68k_run_ahead', M + 'Run copies of the machine ahead on worker threads without changing it; variants run in parallel with different held keys or joypad buttons. Was arcl_run_ahead (that name still works).',
  obj({'frames': FR(1, 3600), 'keys': {'type': 'array', 'items': S}, 'buttons': {'type': 'array', 'items': S}, 'path': S, 'variants': {'type': 'array', 'items': {'type': 'object'}}}, ['frames'])),
]
T['l3'] = [
 ('arcl_video', C + 'Read CRTC and text/graphic scroll geometry.', obj()),
 ('arcl_palette', C + 'Read the graphic and text palettes.', obj()),
 ('arcl_sprites', C + 'Read the sprite and BG registers.', obj()),
 ('arcl_dma', C + 'Read the DMAC channels.', obj()),
 ('arcl_irq', C + 'Read the MFP and IOC interrupt state.', obj()),
 ('arcl_vram', C + 'Read GVRAM or TVRAM bytes (region gvram/tvram, address, length).', obj({'region': {'type': 'string', 'enum': ['gvram', 'tvram']}, 'address': ADDR, 'length': FR(1, 65536)}, ['region'])),
 ('x68k_opm', M + 'Read the OPM (YM2151) register write shadow.', obj()),
 ('x68k_n3d', M + 'The native 3D extension (Olivia, MMIO 0xeb5000): last_frame gives polys_drawn and pixels_drawn for the frame last drawn, after near-plane clipping and backface culling, and overdraw_x100 = pixels_drawn / viewport area x100. Also reports the viewport and z-buffer, projection (center, focal Q8.8, near Q16.16), light, fog, the 3x4 Q16.16 view matrix and every loaded model slot. timing counts PRESENTs consumed by the rasterizer; host metrics reset on load. N3D is in the save state. Does not advance the machine.', obj({}, None, {'additionalProperties': False})),
]
T['l4'] = [
 ('arcl_snapshot', C + 'Named in-memory snapshots (action save/load/delete/list; create and restore are aliases of save and load; name, with the aliases slot and snapshot_name). They do not survive the process; use arcl_save_state for that.', obj({'action': {'type': 'string', 'enum': ['save', 'load', 'delete', 'list', 'create', 'restore']}, 'name': S, 'slot': S, 'snapshot_name': S}, ['action'])),
 ('arcl_rewind', C + 'Frame-interval rewind ring (action enable/disable/status/rewind, interval, steps).', obj({'action': {'type': 'string', 'enum': ['enable', 'disable', 'status', 'rewind']}, 'interval': FR(10, 36000), 'steps': {'type': 'integer', 'minimum': 1}}, ['action'])),
 ('arcl_speed', C + 'Frames per wall-clock second since arcl_resume, and the nominal rate.', obj()),
]

def goose_lit(text):
    out = []
    for ch in text:
        if ch == '\\': out.append('\\\\')
        elif ch == '"': out.append('\\"')
        else: out.append(ch)
    return '"' + ''.join(out) + '"'

lines = ['fn tools_list(id_buf: const u8[:]) {',
         '    // この関数は tools/gen_tools.py で作ったもの。tool を足すときは表を直して作り直す。',
         '    var resp: u8[>..] = [];',
         '    format(resp, "{\\"jsonrpc\\":\\"2.0\\",\\"id\\":", id_buf, ",\\"result\\":{\\"tools\\":[");',
         '    var first = true;']
masks = {'control': None, 'l0': 'MCP_LAYER_L0', 'l1': 'MCP_LAYER_L1', 'l2': 'MCP_LAYER_L2', 'l3': 'MCP_LAYER_L3', 'l4': 'MCP_LAYER_L4'}
for layer, tools in T.items():
    ind = '    '
    if masks[layer]:
        lines.append('    if (g_mcp_layers & %s) != 0 {' % masks[layer])
        ind = '        '
    for name, desc, schema in tools:
        entry = json.dumps({'name': name, 'description': desc, 'inputSchema': schema}, separators=(',', ':'), ensure_ascii=True)
        lines.append(ind + 'if !first { resp.append(","); }')
        lines.append(ind + 'first = false;')
        lines.append(ind + 'resp.append(' + goose_lit(entry) + ');')
    if masks[layer]:
        lines.append('    }')
lines += ['    resp.append("]}}");', '    c_io_write_line(resp[0], resp.len as i32);', '}', '']
sys.stdout.write('\n'.join(lines))
