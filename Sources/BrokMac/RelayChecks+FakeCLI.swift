#if DEBUG
import AppKit
import Combine
import Foundation
import BrokKit
import WebKit

/// A Claude Code stand-in on Engines' stream-json wire (ClaudeDriver): answers the start-up request,
/// replays each user message, speaks MCP to the helper named in --mcp-config. In Relay's run (its system prompt says "You are Brok, the user's personal assistant", or "You are Relay" before the rename) it calls Relay's tools; in a
/// delegated run it lists its tools, tries one of Relay's, and answers.
let fakeRelayClaude = #"""
#!/usr/bin/python3 -I
import json, os, subprocess, sys, time, datetime
here = os.path.dirname(os.path.abspath(sys.argv[0]))
args = sys.argv[1:]
if args == ["--version"]:
    print("2.1.325 (Claude Code)"); sys.exit(0)
if args[:2] == ["auth", "status"]:
    print(json.dumps({"loggedIn": True, "authMethod": "claude.ai", "apiProvider": "firstParty"})); sys.exit(0)
log = open(os.path.join(here, "log.jsonl"), "a")
def record(obj):
    log.write(json.dumps(obj) + "\n"); log.flush()
record({"cli_boot": os.getpid()})
def arg(name):
    return args[args.index(name) + 1] if name in args else ""
session = "fake-%d" % os.getpid()
def next_prompt():
    # One stdin line per message on a stdin that stays open; the start-up request comes first.
    while True:
        line = sys.stdin.readline()
        if not line:
            return None
        message = json.loads(line)
        if message.get("type") == "control_request":
            print(json.dumps({"type": "control_response", "response": {"subtype": "success", "request_id": message["request_id"],
                "response": {"current_permission_mode": "dontAsk"}}}), flush=True)
            continue
        if message.get("type") != "user":
            continue
        print(json.dumps({"type": "system", "subtype": "init", "session_id": session, "permissionMode": "dontAsk"}), flush=True)
        # --replay-user-messages: says when a model call took the line in.
        print(json.dumps({"type": "user", "message": message["message"], "uuid": message.get("uuid"), "isReplay": True}), flush=True)
        content = message["message"]["content"]
        return "".join(b.get("text", "") for b in content if b.get("type") == "text") if isinstance(content, list) else content
def system_prompt():
    path = arg("--append-system-prompt-file")
    return open(path).read() if path else arg("--append-system-prompt")
# "You are Brok, a browser assistant" is every other run's prompt, so the persona line is matched whole.
relay = any(name in system_prompt() for name in ("You are the user's personal assistant in Brok", "You are Brok, the user's personal assistant", "You are Relay"))
def answer(text):
    print(json.dumps({"type": "assistant", "parent_tool_use_id": None, "message": {"role": "assistant", "content": [{"type": "text", "text": text}]}}), flush=True)
    print(json.dumps({"type": "result", "subtype": "success", "is_error": False, "stop_reason": "end_turn", "session_id": session,
        "usage": {"input_tokens": 10, "output_tokens": 5}, "queued_turn_count": 0}), flush=True)
def wait_gate(name, timeout=15):
    deadline = time.monotonic() + timeout
    while not os.path.exists(os.path.join(here, name)) and time.monotonic() < deadline:
        time.sleep(0.05)
    if not os.path.exists(os.path.join(here, name)):
        raise RuntimeError("S9 fixture gate timed out: " + name)
servers = json.loads(arg("--mcp-config"))["mcpServers"]
if not servers:
    # A helper request (StructuredAgent), with no MCP tools. The host releases only this routing request.
    prompt = next_prompt() or ""
    if "S9 ROUTE GUARD" not in prompt:
        sys.exit(1)
    record({"s9_route_received": prompt})
    wait_gate("s9-route-release")
    answer(json.dumps({"mode": "answer", "project_id": None, "candidates": [], "confidence": 1.0,
                       "reason": "Synthetic routing fixture", "title": "S9 routed request"}))
    sys.exit(0)
server = servers["brok_browser"]
mcp = subprocess.Popen([server["command"]] + server["args"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
n = [0]
def rpc(method, params):
    n[0] += 1
    mcp.stdin.write(json.dumps({"jsonrpc": "2.0", "id": n[0], "method": method, "params": params}) + "\n"); mcp.stdin.flush()
    return json.loads(mcp.stdout.readline())
def call(name, arguments):
    # A tool kept out of the list (ToolGroups) runs through tool_run, as a model would call it.
    if name not in names and "tool_run" in names:
        arguments, name = {"name": name, "arguments": arguments}, "tool_run"
    r = rpc("tools/call", {"name": name, "arguments": arguments})["result"]
    text = r["content"][0]["text"]
    if r.get("isError"): return {"error": text}
    return json.loads(text)
record({"cli_start": os.getpid()})
rpc("initialize", {})
names = [t["name"] for t in rpc("tools/list", {})["result"]["tools"]]
record({"cli_tools": os.getpid()})
turns = 0
while True:
    prompt = next_prompt()
    if prompt is None:
        break
    turns += 1
    if relay:
        import stat
        st = os.fstat(1)
        record({"prompt": prompt, "system_prompt": system_prompt(), "model": arg("--model"), "pid": os.getpid(), "turn": turns,
                "fd1": ("pipe" if stat.S_ISFIFO(st.st_mode) else ("char" if stat.S_ISCHR(st.st_mode) else "other")),
                "fd1_dev": st.st_dev, "fd1_ino": st.st_ino})
    if relay and "\u27e6Relay\u27e7 Morning brief" in prompt:
        if "look_set" in prompt:
            record({"brief_look": call("look_set", {"preset": "Ember", "reason": "A warm morning"})})
        record({"brief": prompt})
        answer("Good morning. Your day is clear.")
    elif relay and "\u27e6Relay\u27e7 Check-in" in prompt:
        record({"checkin_look": call("look_set", {"preset": "Mono"})})
        record({"checkin_look2": call("look_set", {"preset": "Mono"})})
        record({"checkin": prompt})
        answer("NOTHING")
    elif relay and "\u27e6Relay\u27e7 Something in Brok needs attention" in prompt:
        record({"attention": prompt})
        answer("Your Claude Code run failed; I can retry it.")
    elif relay and "A run you delegated finished" in prompt:
        record({"report": prompt})
        answer("Your run finished.")
    elif relay and "S9 LIVE REPLY" in prompt:
        record({"s9_reply_received": prompt})
        wait_gate("s9-reply-release")
        answer("S9 live reply finished")
    elif relay and "Request from Script, an app you paired with Brok:\nsay hello" in prompt:
        # This checks the paired request/reply transport, not another tool workflow.
        answer("Hello from the paired-app check.")
    elif relay and "CHIP ALONE 5519" in prompt:
        # The attachment-only check needs a reply, not another delegation or memory write.
        answer("Attachment received.")
    elif relay and "SETUP OFFER HUMAN" in prompt:
        record({"setup_offer": call("setup_offer", {"topic": "anywhere"})})
        answer("You can choose the shortcut on the card.")
    elif relay and "SETUP OFFER AUTOMATIC" in prompt:
        record({"setup_denied": call("setup_offer", {"topic": "check_ins"})})
        answer("No setup change was made.")
    elif relay and "WARM PING" in prompt:
        # The warm-thread check: a second turn on the same process answers from the same pid.
        answer("warm pong from %d" % os.getpid())
    elif relay and ("Please delegate a check task." in prompt or "SLOW" in prompt):
        if "Please delegate a check task." in prompt:
            record({"first_delegation_ready": prompt})
            wait_gate("first-delegation-release")
        record({"relay_tools": names, "prompt_relay": True})
        if "SLOW" in prompt:
            started = call("agent_start", {"task": "SLOW child", "destination": "answer"})
            record({"slow_child": started})
            if "SLOW HOLD" in prompt:
                time.sleep(60)
            else:
                # Like Claude Code, which reads its open stdin between steps: words sent meanwhile end the wait.
                import select
                select.select([sys.stdin], [], [], 60)
            answer("slow done")
        else:
            record({"overview": call("agent_status", {})})
            started = call("agent_start", {"task": "CHILD please say hi", "destination": "answer", "agent": "claude"})
            record({"started": started})
            waited = {}
            for _ in range(4):
                waited = call("agent_wait", {"runs": [started.get("run", "")], "seconds": 10})
                if not waited.get("still_working"): break
            record({"waited": waited})
            record({"remembered": call("remember", {"text": "Prefers Codex for Swift work", "quote": "use codex for swift"})})
            record({"recalled": call("recall", {"query": "which agent for swift"})})
            at = (datetime.datetime.now().astimezone() + datetime.timedelta(hours=1)).isoformat(timespec="seconds")
            record({"reminded": call("reminder_create", {"text": "Stretch", "at": at, "repeat": "daily"})})
            record({"look_got": call("look_get", {})})
            record({"look_set": call("look_set", {"look": {"name": "Check Look", "palette": {"primary": "#2fd27a"}, "states": {"thinking": {"formation": "helix", "core": "heart"}}}, "reason": "A check"})})
            record({"look_bad": call("look_set", {"look": {"rings": {"count": 99}, "states": {"idle": {"formation": "blob"}}}})})
            record({"look_show": call("look_show", {"state": "tour", "seconds": 4})})
            record({"look_undo": call("look_undo", {})})
            record({"look_preset": call("look_set", {"preset": "Ember", "reason": "Back to a preset"})})
            answer("Relay finished: delegated, waited, remembered and scheduled.")
    elif relay:
        raise RuntimeError("Unexpected Relay fixture prompt: " + prompt)
    elif "FAIL this run" in prompt:
        print(json.dumps({"type": "result", "subtype": "error_during_execution", "result": "Credit balance is too low", "is_error": True, "session_id": session}), flush=True)
    else:
        if "HERE BINDING" in prompt:
            record({"here_bound_tabs": call("tabs" if "tabs" in names else "list_tabs", {})})
            wait_gate("here-binding-follow-release" if "follow-up" in prompt else "here-binding-first-release", timeout=30)
        if "S9 ROUTE GUARD" in prompt:
            record({"s9_route_child": os.getpid()})
        record({"child_tools": names})
        record({"child_refused": call("agent_status", {}).get("error", "")})
        if "SLOW" in prompt:
            time.sleep(60)
        answer("child says hi")
        if "S9 ROUTE GUARD" in prompt:
            record({"s9_route_child_done": os.getpid()})
"""#
#endif
