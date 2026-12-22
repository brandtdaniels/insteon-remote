// The control check: what each scope may do, then the device switched and put back.
// It never sends a command twice. After a failure it reads the device before it decides.

/// Runs every check. `send({method, path, token, key, body})` answers `{status, replayed, body}`,
/// `report(name, passed, detail)` shows a line, `newKey()` makes an idempotency key.
/// Answers `{passed, restored}`: `restored` is true only when the device was read back in its first state.
export async function controlCheck({ send, tokens, device, newKey, report }) {
  const commands = `/api/v1/devices/${device}/commands`;
  const call = async (method, path, token, body, key) => {
    const answer = await send({ method, path, token: token ?? "", key: key ?? "", body: body ? JSON.stringify(body) : "" });
    let json = null;
    try { json = JSON.parse(answer.body); } catch {}
    return { ...answer, json };
  };
  const command = (token, action, key) => call("POST", commands, token, { action }, key);
  const read = async () => {
    const answer = await command(tokens.control, "status");
    const value = answer.json?.status?.value;
    if (answer.status !== 200 || (value !== 0 && value !== 255)) {
      throw new Error(`reading the device answered ${answer.status} ${answer.json?.code ?? value ?? ""}`.trim());
    }
    return value === 255 ? "on" : "off";
  };
  let passed = true;
  const check = (name, ok, detail) => { passed &&= ok; report(name, ok, detail); return ok; };
  const refused = (answer) => answer.status === 403 && answer.json?.code === "forbidden" && answer.json?.sent === false;
  const said = (answer) => [answer.status, answer.json?.code ?? answer.json?.outcome].filter(Boolean).join(" ");

  let first = null, commanded = false, restored = false;
  try {
    const none = await call("GET", "/api/v1/devices");
    check("No token is refused", none.status === 401, said(none));
    const list = await call("GET", "/api/v1/devices", tokens.routes);
    check("Routes token reads devices", list.status === 200 && !!list.json?.devices?.some((d) => d.address === device), said(list));

    first = await read();
    check("Control token reads the plug", true, first);
    // Asks for the state it is in already, so a scope that failed to refuse would change nothing.
    const routes = await command(tokens.routes, first);
    check("Routes token can't send a command", refused(routes), said(routes));
    const write = await call("DELETE", "/api/v1/routes/scope-check", tokens.control);
    check("Control token can't change routes", refused(write), said(write));
    if (!passed) return { passed, restored: true };

    const other = first === "on" ? "off" : "on", key = newKey();
    commanded = true;
    const sent = await command(tokens.control, other, key);
    check(`Turn ${other}`, sent.status === 200 && !sent.replayed, said(sent));
    const changed = await read();
    check(`Plug reads ${other}`, changed === other, changed);
    if (sent.status === 200) {
      const again = await command(tokens.control, other, key);
      check("Same request again is replayed, not resent", again.status === 200 && again.replayed, said(again));
    }
  } catch (error) {
    check("Stopped early", false, String(error?.message ?? error));
  }
  if (!commanded) return { passed, restored: true };
  try {
    if (await read() !== first) {
      const back = await command(tokens.control, first, newKey());
      check(`Turn back ${first}`, back.status === 200, said(back));
    }
    const last = await read();
    restored = check(`Plug reads ${first} again`, last === first, last);
  } catch (error) {
    check("Put the plug back", false, String(error?.message ?? error));
  }
  return { passed, restored };
}
