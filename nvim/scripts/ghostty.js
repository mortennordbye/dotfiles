// Control one Ghostty process from Neovim; used by lua/config/ghostty.lua.
//
//   osascript -l JavaScript ghostty.js <ghostty pid> <command> [args...]
//
//   ls                          one line per terminal: <id> <tty>
//   split <id> <dir> <json>     split a terminal (right, left, down, up) and
//                               print the new terminal's id. json: {command,
//                               cwd, env: ["K=V"]}, all optional
//   act <id> <action>...        run Ghostty actions, such as goto_split:right
//   text <id> <text>            paste text
//   key <id> <key> [modifiers]  press a key
//   close <id>
//
// Why raw Apple Events: with one Ghostty process per window (`open -na`), a
// normal AppleScript `tell application "Ghostty"` reaches whichever process
// macOS picks, not the one Neovim runs in. An event addressed to a pid always
// reaches the right one. The four-letter codes are from Ghostty.sdef in the
// app bundle.
ObjC.import("Foundation");

const code = (s) => s.split("").reduce((n, c) => n * 256 + c.charCodeAt(0), 0);
const Desc = $.NSAppleEventDescriptor;
const str = (s) => Desc.descriptorWithString(s);
const type = (s) => Desc.descriptorWithTypeCode(code(s));
const enumv = (s) => Desc.descriptorWithEnumCode(code(s));

function record(fields) {
  const r = Desc.recordDescriptor;
  for (const k in fields) r.setDescriptorForKeyword(fields[k], code(k));
  return r;
}

const object = (want, form, seld, from) =>
  record({ want: type(want), form: enumv(form), seld, from: from || Desc.nullDescriptor }).coerceToDescriptorType(
    code("obj "),
  );
const terminal = (id) => object("Gtrm", "ID  ", str(id));
const property = (name, of) => object("prop", "prop", type(name), of);

let target;

function send(id, params) {
  const event = Desc.appleEventWithEventClassEventIDTargetDescriptorReturnIDTransactionID(
    code(id.slice(0, 4)),
    code(id.slice(4)),
    target,
    -1,
    0,
  );
  for (const k in params) event.setParamDescriptorForKeyword(params[k], code(k));
  const err = Ref();
  const reply = event.sendEventWithOptionsTimeoutError(3 /* wait for the reply */, 5, err);
  if (reply.isNil()) throw new Error(id + ": " + ObjC.unwrap(err[0].localizedDescription));
  const errn = reply.paramDescriptorForKeyword(code("errn"));
  if (!errn.isNil() && errn.int32Value !== 0) {
    const msg = reply.paramDescriptorForKeyword(code("errs"));
    throw new Error(id + ": " + (msg.isNil() ? "error " + errn.int32Value : ObjC.unwrap(msg.stringValue)));
  }
  return reply.paramDescriptorForKeyword(code("----"));
}

function strings(list) {
  const out = [];
  for (let i = 1; i <= list.numberOfItems; i++) out.push(ObjC.unwrap(list.descriptorAtIndex(i).stringValue));
  return out;
}

const commands = {
  ls() {
    // "all ", in little-endian byte order
    const all = Desc.descriptorWithDescriptorTypeData(code("abso"), $(" lla").dataUsingEncoding(1));
    const every = object("Gtrm", "indx", all);
    const ids = strings(send("coregetd", { "----": property("ID  ", every) }));
    const ttys = strings(send("coregetd", { "----": property("Gtty", every) }));
    return ids.map((id, i) => id + " " + ttys[i]).join("\n");
  },
  split(id, dir, json) {
    const o = JSON.parse(json || "{}");
    const conf = {};
    if (o.command) conf.GScC = str(o.command);
    if (o.cwd) conf.GScD = str(o.cwd);
    if (o.env) {
      conf.GScE = Desc.listDescriptor;
      o.env.forEach((kv, i) => conf.GScE.insertDescriptorAtIndex(str(kv), i + 1));
    }
    const dirs = { right: "GSrt", left: "GSlf", down: "GSdn", up: "GSup" };
    const made = send("GhstSplt", { "----": terminal(id), GSpd: enumv(dirs[dir]), GSpS: record(conf) });
    // the reply is an object specifier: terminal id "..."
    const spec = made.coerceToDescriptorType(code("reco"));
    return ObjC.unwrap(spec.descriptorForKeyword(code("seld")).stringValue);
  },
  act(id, ...actions) {
    for (const a of actions) send("GhstPfAc", { "----": str(a), GonT: terminal(id) });
  },
  text(id, text) {
    send("GhstInTx", { "----": str(text), GItT: terminal(id) });
  },
  key(id, key, mods) {
    const params = { "----": str(key), GKeT: terminal(id) };
    if (mods) params.GKeM = str(mods);
    send("GhstSKey", params);
  },
  close(id) {
    send("GhstClos", { "----": terminal(id) });
  },
  // only used by hand, to test in a window of its own
  window() {
    send("GhstNWin", {});
  },
};

function run(argv) {
  target = Desc.descriptorWithProcessIdentifier(parseInt(argv[0], 10));
  return commands[argv[1]](...argv.slice(2)) || "";
}
