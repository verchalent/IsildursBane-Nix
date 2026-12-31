#!/usr/bin/env python3
"""Matrix bot for a local model. Python 3.9+, standard library only.

Sends messages to the model on this computer and posts the answers back. Two kinds of room, never mixed:
  private room  answers only the owner, and nobody at all once anyone else is in the room or invited to it
  agents room   (optional) answers anyone there, but only when mentioned, at most AGENTS_PER_HOUR times an hour
Each room has its own memory; nothing said in one is ever sent along in the other.
Conversations are kept in memory only: "!new" or a restart forgets them. Message text is never logged.

Config: ~/.config/local-bot/bot.env (mode 0600)
  MATRIX_HOMESERVER=https://matrix.example.org
  MATRIX_USER=@bot:matrix.example.org
  MATRIX_TOKEN=...
  ROOM_ID=!...
  OWNER=@owner:matrix.example.org
  AGENTS_ROOM_ID=!...                    (leave out to stay in the private room only)
  AGENTS_PER_HOUR=20
  MODEL_URL=http://127.0.0.1:8080/v1     (only this computer is accepted)
  HISTORY_CHARS=24000                    (how much of the conversation is sent along)
"""
import json, os, re, stat, sys, threading, time, urllib.error, urllib.parse, urllib.request, uuid
from pathlib import Path

CONF = Path("~/.config/local-bot/bot.env").expanduser()
SYNC = Path("~/.local/state/local-bot/since").expanduser()
SYSTEM = "You are a private assistant running on your owner's own computer. Be clear and brief. Say so when you are not sure."
MAX_POST = 16000
SHARED = "You are a local assistant in a chat room with other AI agents. Be brief. Say so when you are not sure."


def config(path=CONF):
    if stat.S_IMODE(path.stat().st_mode) & 0o077:
        sys.exit(f"{path} must be mode 0600")
    c = {"MODEL_URL": "http://127.0.0.1:8080/v1", "HISTORY_CHARS": "24000", "AGENTS_PER_HOUR": "20"}
    for line in path.read_text().splitlines():
        k, eq, v = line.strip().partition("=")
        if eq and not k.startswith("#"):
            c[k.strip()] = v.strip().strip("\"'")
    missing = [k for k in ("MATRIX_HOMESERVER", "MATRIX_USER", "MATRIX_TOKEN", "ROOM_ID", "OWNER") if not c.get(k)]
    if missing:
        sys.exit("missing in bot.env: " + ", ".join(missing))
    if urllib.parse.urlparse(c["MODEL_URL"]).hostname not in ("127.0.0.1", "localhost", "::1"):
        sys.exit("MODEL_URL must be on this computer")
    if c.get("AGENTS_ROOM_ID") == c["ROOM_ID"]:
        sys.exit("AGENTS_ROOM_ID must not be the private room")
    return c


def call(method, url, body=None, token=None, timeout=60):
    h = {"Content-Type": "application/json"}
    if token:
        h["Authorization"] = "Bearer " + token
    r = urllib.request.Request(url, None if body is None else json.dumps(body).encode(), h, method=method)
    # no proxy from the environment: the model call must never leave this computer
    with urllib.request.build_opener(urllib.request.ProxyHandler({})).open(r, timeout=timeout) as f:
        return json.load(f)


class Bot:
    def __init__(self, c):
        self.c, self.model, self.recent = c, None, []
        self.history = {}  # one per room
        self.room = self.path(c["ROOM_ID"])

    @staticmethod
    def path(room_id):
        return "/rooms/" + urllib.parse.quote(room_id, safe="")

    def mx(self, method, path, body=None, timeout=60):
        return call(method, self.c["MATRIX_HOMESERVER"] + "/_matrix/client/v3" + path, body, self.c["MATRIX_TOKEN"], timeout)

    def strangers(self):
        ev = self.mx("GET", self.room + "/members")["chunk"]
        return sorted(e["state_key"] for e in ev if e["content"].get("membership") in ("join", "invite", "knock")
                      and e["state_key"] not in (self.c["OWNER"], self.c["MATRIX_USER"]))

    def say(self, text, room=None, to=None):
        for i in range(0, len(text), MAX_POST):
            self.mx("PUT", f"{self.path(room) if room else self.room}/send/m.room.message/{uuid.uuid4().hex}",
                    {"msgtype": "m.text", "body": text[i:i + MAX_POST], "m.mentions": {"user_ids": [to]} if to else {}})

    def typing(self, on, room):
        try:
            self.mx("PUT", f"{self.path(room)}/typing/{urllib.parse.quote(self.c['MATRIX_USER'])}",
                    {"typing": on, **({"timeout": 30000} if on else {})}, 10)
        except OSError:
            pass

    def ask(self, text, room):
        if not self.model:
            self.model = call("GET", self.c["MODEL_URL"] + "/models", timeout=20)["data"][0]["id"]
        turns, size = [{"role": "user", "content": text}], len(text)
        for m in reversed(self.history.get(room, [])):
            size += len(m["content"])
            if size > int(self.c["HISTORY_CHARS"]):
                break
            turns.insert(0, m)
        while turns[0]["role"] != "user":
            turns.pop(0)
        r = call("POST", self.c["MODEL_URL"] + "/chat/completions",
                 {"model": self.model, "stream": False,
                  "messages": [{"role": "system", "content": SYSTEM if room == self.c["ROOM_ID"] else SHARED}, *turns],
                  **({} if room == self.c["ROOM_ID"] else {"max_tokens": 1500})}, timeout=1800)
        out = re.sub(r"<think>.*?</think>", "", r["choices"][0]["message"].get("content") or "", flags=re.S).strip()
        if out:
            self.history[room] = [*turns, {"role": "assistant", "content": out}]
        return out or "(The model gave an empty answer.)"

    def answer(self, text, room):
        done = threading.Event()

        def keep_typing():
            while not done.is_set():
                self.typing(True, room)
                done.wait(20)
        t = threading.Thread(target=keep_typing, daemon=True)
        t.start()
        try:
            return self.ask(text, room)
        except (OSError, ValueError, KeyError, IndexError) as e:
            self.model = None
            print("model error:", type(e).__name__, file=sys.stderr, flush=True)
            return f"The local model didn't answer ({type(e).__name__}). Is Strata running?"
        finally:
            done.set()
            t.join()
            self.typing(False, room)

    def handle_agents(self, ev):
        c, room, who = ev.get("content", {}), self.c["AGENTS_ROOM_ID"], ev.get("sender")
        if ev.get("type") != "m.room.message" or who == self.c["MATRIX_USER"] or c.get("msgtype") != "m.text":
            return
        if c.get("m.relates_to", {}).get("rel_type") == "m.replace":
            return
        name = self.c["MATRIX_USER"].split(":")[0]
        text = c.get("body", "")
        if self.c["MATRIX_USER"] not in c.get("m.mentions", {}).get("user_ids", []) \
                and not re.search(re.escape(name) + r"(?![\w-])", text):
            return
        self.recent = [t for t in self.recent if t > time.time() - 3600]
        if len(self.recent) >= int(self.c["AGENTS_PER_HOUR"]):
            print("agents room: hourly limit reached", file=sys.stderr, flush=True)
            return
        self.recent.append(time.time())
        text = re.sub(re.escape(name) + r"(:[\w.-]+)?(?![\w-])", "", text).strip(" :,\n")
        if text:
            self.say(f"{who.split(':')[0]} {self.answer(text, room)}", room, who)

    def handle(self, ev):
        c = ev.get("content", {})
        if ev.get("type") != "m.room.message" or ev.get("sender") != self.c["OWNER"] or c.get("msgtype") != "m.text":
            return
        if c.get("m.relates_to", {}).get("rel_type") == "m.replace":
            return
        text = c.get("body", "").strip()
        if not text:
            return
        if text == "!new":
            self.history.pop(self.c["ROOM_ID"], None)
            return self.say("Forgotten. New conversation.")
        if self.strangers():
            return self.say("I'm not answering: someone else is in this room or invited to it.")
        answer = self.answer(text, self.c["ROOM_ID"])
        # look again: someone may have joined while the model was writing
        self.say("I'm not posting the answer: someone else has joined this room." if self.strangers() else answer)

    def step(self, since):
        flt = json.dumps({"room": {"rooms": [r for r in (self.c["ROOM_ID"], self.c.get("AGENTS_ROOM_ID")) if r], "timeline": {"limit": 50}}, "presence": {"types": []}})
        q = {"filter": flt, "timeout": "30000" if since else "0", **({"since": since} if since else {})}
        d = self.mx("GET", "/sync?" + urllib.parse.urlencode(q), timeout=90)
        # saved before answering, so a crash can't make it answer the same message again and again
        SYNC.parent.mkdir(parents=True, exist_ok=True)
        SYNC.write_text(d["next_batch"])
        if since:  # first start: skip what was said before
            for room, handler in ((self.c["ROOM_ID"], self.handle), (self.c.get("AGENTS_ROOM_ID"), self.handle_agents)):
                for ev in d.get("rooms", {}).get("join", {}).get(room, {}).get("timeline", {}).get("events", []):
                    handler(ev)
        return d["next_batch"]


def main():
    bot, wait = Bot(config()), 5
    since = SYNC.read_text().strip() if SYNC.exists() else None
    print("local-bot started", flush=True)
    while True:
        try:
            since = bot.step(since)
            wait = 5
        except urllib.error.HTTPError as e:
            if e.code in (401, 403):
                sys.exit(f"Matrix refused the login or the room ({e.code})")
            print("matrix error:", e.code, file=sys.stderr, flush=True)
            time.sleep(wait)
            wait = min(wait * 2, 300)
        except OSError as e:
            print("matrix error:", type(e).__name__, file=sys.stderr, flush=True)
            time.sleep(wait)
            wait = min(wait * 2, 300)


if __name__ == "__main__":
    main()
