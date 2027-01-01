// What guest.sh runs in a pod of the guest's own image, beside the installation: a model provider with a script, and the
// people who sign in and talk to Pi Roam through its service. It reads passwords on standard input and prints no secret but the
// answer of `keys`. Everything here is made up for the proof.
//   node guest.mjs provider | keys | use | kept <refused words or -> | change
import assert from "node:assert/strict";
import { createHash, randomBytes, randomUUID } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { createServer, request } from "node:http";
import { text } from "node:stream/consumers";
import { createHost, isChordError, LINK_PROTOCOL, Me, ThingsList, TOKEN_PROTOCOL, BACKGROUND_CONTEXT as context, webSocketLink, Workspace } from "@earendil-works/pi-roam/v1";
import { ThisDevice } from "@earendil-works/pi-roam/v1/environments";
import { Files } from "@earendil-works/pi-roam/v1/files";
import { ModelProvider } from "@earendil-works/pi-roam/v1/providers";
import { AgentConversation, AgentKind, ROOT_MAIN, SessionWorkspace } from "@earendil-works/pi-roam/v1/sessions";
import { WebSocket } from "ws";

const { BASE, GUEST, GUEST_HOST, PROVIDER } = process.env;
const STATE = "/tmp/proof.json";
const KEY = "/tmp/provider-key";
const OWNER = "owner@north.example.org";
const MEMBER = "member@north.example.org";
const MODEL = "proof-name";
const say = (what) => console.error(`guest: ${what}`);
const random = () => randomBytes(32).toString("base64url");

async function until(what, probe, ms = 120_000) {
	const end = Date.now() + ms;
	for (let last; ; await new Promise((done) => setTimeout(done, 1000))) {
		try {
			const value = await probe();
			if (value) return value;
			last = value;
		} catch (error) {
			last = error;
		}
		if (Date.now() > end) throw new Error(`${what}: not within ${ms / 1000} s`, { cause: last });
	}
}

// ---- the model provider: `CALL <tool> <arguments>` in the newest message makes that call, and everything else is answered.
function provider() {
	const key = `proof-${random()}`;
	writeFileSync(KEY, key, { mode: 0o600 });
	let count = 0;
	createServer(async (req, res) => {
		if (req.url === "/count") return res.end(String(count));
		if (req.headers.authorization !== `Bearer ${key}`) return res.writeHead(401).end();
		const body = JSON.parse(await text(req));
		count++;
		const newest = body.messages.findLast(({ role }) => role !== "system" && role !== "developer");
		const said = typeof newest.content === "string" ? newest.content : (newest.content ?? []).map((part) => part.text ?? "").join("");
		const call = newest.role === "user" && /CALL (\w+) (\{.*\})/.exec(said);
		const delta = call
			? { role: "assistant", tool_calls: [{ index: 0, id: `call_${count}`, type: "function", function: { name: call[1], arguments: call[2] } }] }
			: { role: "assistant", content: `scripted answer ${/NOTE (\w+)/.exec(said)?.[1] ?? newest.role}` };
		const usage = { prompt_tokens: 10, completion_tokens: 5, total_tokens: 15 };
		const head = { id: `chatcmpl-${count}`, created: 1, model: body.model };
		const finish_reason = call ? "tool_calls" : "stop";
		if (!body.stream) {
			const message = { ...delta, ...(call ? { content: null } : {}) };
			res.writeHead(200, { "content-type": "application/json" });
			return res.end(JSON.stringify({ ...head, object: "chat.completion", choices: [{ index: 0, message, finish_reason }], usage }));
		}
		res.writeHead(200, { "content-type": "text/event-stream" });
		const send = (choices, more) => res.write(`data: ${JSON.stringify({ ...head, object: "chat.completion.chunk", choices, ...more })}\n\n`);
		send([{ index: 0, delta, finish_reason: null }]);
		send([{ index: 0, delta: {}, finish_reason }]);
		send([], { usage });
		res.end("data: [DONE]\n\n");
	}).listen(8080, () => say("the model provider listens"));
}

// ---- Heimdall, as its sign-in page and its console use it.
async function api(method, path, body, headers = {}) {
	const answer = await fetch(`${BASE}${path}`, {
		method,
		headers: { ...(body === undefined ? {} : { "content-type": "application/json" }), ...headers },
		...(body === undefined ? {} : { body: JSON.stringify(body) }),
	});
	const said = await answer.text();
	// The body of an error names its code and no secret.
	if (!answer.ok) throw new Error(`${method} ${path}: ${answer.status} ${said.slice(0, 300)}`);
	return said === "" ? undefined : JSON.parse(said);
}

/** Goes through the sign-in that `authorize` begins; the address Heimdall sends the browser back to. */
async function through(authorize, email, password) {
	const began = await fetch(authorize, { redirect: "manual" });
	assert.equal(began.status, 302, "Heimdall begins a sign-in");
	const transaction = new URL(began.headers.get("location"), BASE).searchParams.get("txn");
	assert.ok(transaction, "the sign-in page gets a transaction");
	const cookie = began.headers.getSetCookie().map((one) => one.split(";")[0]).join("; ");
	const step = (name, body) => api("POST", `/heimdall/v1/signin/${name}`, { transaction, ...body }, { cookie, origin: BASE });
	let at = await step("password", { email, password });
	// A password that somebody else set is changed at the first sign-in.
	if (at.state === "new_password") at = await step("new-password", { password: `${password}-own` });
	if (at.state === "consent") at = await step("consent", { allow: true });
	assert.equal(at.state, "ready", "the sign-in is ready");
	return new URL((await step("finish", {})).redirect_to);
}

/** What the console does as the owner: its authorization header. */
async function consoleOf(password) {
	const verifier = randomBytes(48).toString("base64url");
	const client = { client_id: "cli_yggdrasil", redirect_uri: `${BASE}/console/callback` };
	const query = new URLSearchParams({
		...client,
		response_type: "code",
		scope: "openid email profile",
		state: random(),
		nonce: random(),
		code_challenge: createHash("sha256").update(verifier).digest("base64url"),
		code_challenge_method: "S256",
	});
	const back = await through(`${BASE}/heimdall/authorize?${query}`, OWNER, password);
	const code = back.searchParams.get("code");
	assert.ok(code, "the console gets a code");
	const form = new URLSearchParams({ ...client, grant_type: "authorization_code", code, code_verifier: verifier });
	const answer = await fetch(`${BASE}/heimdall/token`, { method: "POST", body: form });
	assert.equal(answer.status, 200, "the console gets tokens");
	return { authorization: `Bearer ${(await answer.json()).access_token}` };
}

/** The keys of the guest, a second person, and a model behind the scripted provider. */
async function keys({ owner, member }) {
	const as = await consoleOf(owner);
	const make = (path, body) => api("POST", path, body, { ...as, "idempotency-key": randomUUID() });
	const service = await make("/heimdall/v1/keys", { name: "guest", scopes: ["huginn.call", "heimdall.users.read"] });
	const saga = await make("/heimdall/v1/keys", { name: "guest traces", scopes: ["saga.ingest"] });
	const group = await make("/heimdall/v1/groups", { name: "Desk" });
	await make("/heimdall/v1/users", { email: MEMBER, display_name: "Member", password: member, email_verified: true, groups: [group.id] });
	const at = "/huginn/v1/admin";
	const from = await make(`${at}/providers`, { driver: "openai", name: "Proof provider", base_url: PROVIDER, secret: readFileSync(KEY, "utf8") });
	const model = await make(`${at}/models`, { slug: "proof-model", doors: ["openai_chat"], context_tokens: 128_000, output_tokens: 4096 });
	await make(`${at}/routes`, { model_id: model.id, provider_id: from.id, upstream_model: "proof-upstream" });
	for (const unit of ["input_token", "output_token"])
		await make(`${at}/prices`, { provider_id: from.id, upstream_model: "proof-upstream", unit, credits: 1, per: 1 });
	await make(`${at}/names`, { name: MODEL, models: [{ model: model.id }] });
	say("two keys, a second person and the scripted model are made");
	process.stdout.write(JSON.stringify({ service: service.secret, saga: saga.secret }));
}

// ---- Pi Roam, as a browser behind the ingress reaches it.
function guest(method, path, { body, headers = {} } = {}) {
	return new Promise((resolve, reject) => {
		const req = request(new URL(path, GUEST), { method, headers: { host: GUEST_HOST, ...headers } }, async (res) =>
			resolve({ status: res.statusCode, location: res.headers.location, body: await text(res) }),
		);
		req.on("error", reject).end(body);
	});
}

async function signIn(email, password) {
	const start = await guest("GET", "/_pi-roam/sign-in/odin/");
	assert.equal(start.status, 302, `the guest sends a browser to Heimdall: ${start.body.slice(0, 2000)}`);
	const back = await through(start.location, email, password);
	assert.equal(back.origin, `https://${GUEST_HOST}`, "Heimdall sends the browser back to the guest");
	const page = await guest("GET", `${back.pathname}${back.search}`);
	const handover = /handover: "([\w-]+)"/.exec(page.body)?.[1];
	assert.ok(handover, `the guest signs in: ${/id="status">([^<]*)/.exec(page.body)?.[1]}`);
	const held = await guest("POST", "/_pi-roam/sign-in/odin/token", {
		body: JSON.stringify({ handover }),
		headers: { "content-type": "application/json" },
	});
	return JSON.parse(held.body).token;
}

async function open(token) {
	const socket = new WebSocket(`${GUEST.replace(/^http/, "ws")}/chord`, [LINK_PROTOCOL, `${TOKEN_PROTOCOL}${token}`], {
		headers: { host: GUEST_HOST },
		origin: `https://${GUEST_HOST}`,
	});
	const refused = new Promise((_, no) => socket.on("error", no));
	const page = createHost({ onError: () => {} });
	page.connect(webSocketLink(socket), { principal: { kind: "server" } }, context);
	await Promise.race([page.load([], context), refused]);
	return page;
}

/** The thing of `kind` (or that implements it) that `page` sees at `workspace`. */
async function thing(page, workspace, kind, named = () => true) {
	const list = await page.get(ThingsList, { workspace, kind: "", from: "" }, context);
	const rows = async () => {
		const watch = await list.list.watch(context);
		try {
			return watch.value.rows;
		} finally {
			await watch.stop();
		}
	};
	return until(`a ${kind} at ${workspace || "Pi"}`, async () => (await rows()).find((row) => (row.kind === kind || row.implements === kind) && named(row))?.thing);
}

async function entries(page, session) {
	const held = await page.get(AgentConversation, { session, conversation: ROOT_MAIN }, context);
	return { held, items: (await held.entries({ limit: 100 }, context)).items };
}

/** Sends `said` and waits for `answer` in what that added. */
async function ask(page, session, said, answer) {
	const { held, items } = await entries(page, session);
	await held.submit({ parts: [said], whenBusy: "followUp", requestId: randomUUID() }, context);
	return until(`an answer with ${answer}`, async () => {
		const added = JSON.stringify((await entries(page, session)).items.slice(items.length));
		return added.includes(answer) && added;
	});
}

async function newSession(page) {
	const pi = await page.get(Workspace, { workspace: "" }, context);
	assert.ok(pi.makeWorkspace, "may make a session");
	const { workspace } = await pi.makeWorkspace({ kind: SessionWorkspace.name, name: "Proof", input: { shared: false } }, context);
	const provider = await thing(page, workspace, ModelProvider.name);
	const agent = await thing(page, workspace, AgentKind.name);
	const held = await page.get(AgentKind.contract, { workspace, thing: agent }, context);
	await held.setModel({ model: { provider, model: MODEL, thinking: "off" } }, context);
	return workspace;
}

const bash = (command) => `CALL bash ${JSON.stringify({ command })}`;
// The sum is not in the question, so finding it means that the command ran.
const SUM = bash("echo ran-$((40+2))");
const forbidden = (error) => isChordError(error, "forbidden");

async function use({ owner, member }) {
	const token = await signIn(OWNER, owner);
	const page = await open(token);
	say("Heimdall's owner is signed in to Pi Roam, through the key proxy");
	const session = await newSession(page);
	const note = `n${randomBytes(6).toString("hex")}`;
	await ask(page, session, `NOTE ${note}`, `scripted answer ${note}`);
	say("the scripted model answered in a private session, through Huginn");
	const ran = await ask(page, session, SUM, "scripted answer tool");
	assert.match(ran, /ran-42/, "the owner's agent runs a command");
	say("the owner's agent ran a command on the guest's own machine");
	const looked = await ask(page, session, bash("cat /run/keys/*/key; ls /proc/*/root/run/keys; echo looked-$((40+2))"), "scripted answer tool");
	assert.match(looked, /looked-42/);
	assert.doesNotMatch(looked, /odk_/, "the agent finds no key of the installation");

	const machine = await thing(page, session, ThisDevice.name);
	const files = await page.get(Files, { workspace: session, machine }, context);
	const slot = await files.attach({ name: "proof.txt" }, context);
	const put = await guest("PUT", slot.url, { body: note });
	assert.equal(put.status, 200, "a file is attached");
	assert.match(await ask(page, session, bash(`cat '${slot.path}'; echo`), "scripted answer tool"), new RegExp(note), "the agent reads the attached file");
	const download = `/x/pi.files/download/${session}/${machine}${slot.path.split("/").map(encodeURIComponent).join("/")}`;

	const as = await consoleOf(owner);
	const names = await until("the run in Saga", async () => {
		const { traces } = await api("GET", `/saga/v1/traces?session=${session}`, undefined, as);
		for (const { trace, id } of traces) {
			const tree = await api("GET", `/saga/v1/traces/${trace ?? id}`, undefined, as);
			assert.ok(!JSON.stringify(tree).includes(note), "Saga holds no text of the session");
			const found = new Set(tree.spans.map(({ name }) => name));
			if (["agent.run", "agent.turn", "model.request", "tool.call"].every((name) => found.has(name))) return [...found];
		}
		return undefined;
	});
	say(`Saga has the run without its text: ${names.join(", ")}`);

	const other = await open(await signIn(MEMBER, member));
	await assert.rejects(other.get(AgentConversation, { session, conversation: ROOT_MAIN }, context), forbidden);
	await assert.rejects(other.get(Files, { workspace: "", machine }, context), forbidden);
	const denied = await guest("GET", download, { headers: { authorization: `Bearer ${await signIn(MEMBER, `${member}-own`)}` } });
	assert.equal(denied.status, 403, "the attachment is the owner's");
	say("a second person is signed in, and the owner's session, its file and the machine's files are closed to them");
	// What that person may do with a session at all: Pi Roam's owner gives the role, as on its Share.
	const pi = await page.get(Workspace, { workspace: "" }, context);
	const { me } = await other.get(Me, {}, context);
	const { value: who } = await until("the person", async () => me.watch(context));
	await pi.setRole({ party: { kind: "person", person: who.person }, role: "editor" }, context);
	const theirs = await until("a session of their own", () => newSession(other));
	assert.match(await ask(other, theirs, `NOTE ${note}`, "scripted answer"), new RegExp(note));
	const tried = await ask(other, theirs, SUM, "scripted answer tool");
	assert.doesNotMatch(tried, /ran-42/, "deviceAccess owner: a member's agent runs no command");
	await assert.rejects(other.get(Files, { workspace: theirs, machine }, context), forbidden);
	say("their own session answers, and its agent runs no command on the guest's machine");

	writeFileSync(STATE, JSON.stringify({ token, session, note, download, path: slot.path }), { mode: 0o600 });
	say(`the file lies at ${slot.path}`);
	await Promise.all([page.close(context), other.close(context)]);
}

/** What `use` left is there: the sign-in, the conversation and the file, and the model still answers. */
async function kept() {
	const was = JSON.parse(readFileSync(STATE, "utf8"));
	const page = await open(was.token);
	const before = JSON.stringify((await entries(page, was.session)).items);
	assert.ok(before.includes(`scripted answer ${was.note}`), "the conversation is kept");
	const file = await guest("GET", was.download, { headers: { authorization: `Bearer ${was.token}` } });
	assert.deepEqual([file.status, file.body], [200, was.note], "the file is kept");
	if (was.later) assert.ok(!before.includes(was.later), "what came after the backup is gone");
	const note = `n${randomBytes(6).toString("hex")}`;
	await ask(page, was.session, `NOTE ${note}`, `scripted answer ${note}`);
	say("the sign-in, the conversation and the file are kept, and the model answers");
	await page.close(context);
}

/** Something that a backup taken before does not have. */
async function change() {
	const was = JSON.parse(readFileSync(STATE, "utf8"));
	const page = await open(was.token);
	const later = `n${randomBytes(6).toString("hex")}`;
	await ask(page, was.session, `NOTE ${later}`, `scripted answer ${later}`);
	writeFileSync(STATE, JSON.stringify({ ...was, later }), { mode: 0o600 });
	say("a message is written after the backup");
	await page.close(context);
}

const [step] = process.argv.slice(2);
if (step === "provider") provider();
else {
	const steps = { keys, use, kept, change };
	await steps[step](["keys", "use"].includes(step) ? JSON.parse(await text(process.stdin)) : undefined);
	process.exit(0);
}
