"""A scripted ACP agent. The prompt text selects the behaviour under test."""

import json
import os
import sys

received = []


def send(message):
    print(json.dumps({"jsonrpc": "2.0", **message}), flush=True)


def read():
    line = sys.stdin.readline()
    if not line:
        sys.exit(0)
    message = json.loads(line)
    received.append(message.get("method", "response"))
    return message


def say(text, kind="agent_message_chunk"):
    send({"method": "session/update",
          "params": {"update": {"sessionUpdate": kind, "content": {"type": "text", "text": text}}}})


def ask(method, params):
    send({"id": "agent-1", "method": method, "params": params})
    while True:
        message = read()
        if message.get("id") == "agent-1":
            return message


def prompt(message):
    blocks = [block["text"] for block in message["params"]["prompt"]]
    command = blocks[-1]
    stop = "end_turn"
    if command == "hello":
        print("a warning that is not JSON", flush=True)
        say("thinking", "agent_thought_chunk")
        say("Hel")
        say("lo")
        send({"method": "session/update", "params": {"update": {"sessionUpdate": "from_the_future"}}})
    elif command in ("permission", "cancel"):
        reply = ask("session/request_permission", {
            "toolCall": {"title": "Run a command", "rawInput": {"command": "ls"}},
            "options": [{"optionId": "yes", "name": "Allow", "kind": "allow_once"}],
        })
        outcome = reply["result"]["outcome"]
        say(outcome.get("optionId", outcome["outcome"]))
        if command == "cancel":
            stop = "cancelled"
    elif command == "mcp":
        send({"method": "session/update", "params": {"update": {
            "sessionUpdate": "tool_call_update", "toolCallId": "t1",
            "rawInput": {"providerIdentifier": "aura", "toolName": "look"}}}})
        reply = ask("session/request_permission", {
            "toolCall": {"toolCallId": "t1", "title": "anything"},
            "options": [{"optionId": "yes", "name": "Allow", "kind": "allow_once"}],
        })
        say(reply["result"]["outcome"]["outcome"])
    elif command == "mcp-early":
        reply = ask("session/request_permission", {
            "toolCall": {"toolCallId": "t2", "title": "aura-look: look", "kind": "other"},
            "options": [{"optionId": "yes", "name": "Allow", "kind": "allow_once"}],
        })
        say(reply["result"]["outcome"]["outcome"])
    elif command == "extension":
        reply = ask("vendor/question", {})
        say(json.dumps(reply.get("result") or reply["error"]["code"]))
    elif command == "report":
        say(json.dumps({"blocks": blocks, "methods": received, "argv": sys.argv[1:],
                        "cwd": os.getcwd(), "env": sorted(os.environ)}))
    elif command == "crash":
        sys.exit(1)
    send({"id": message["id"], "result": {"stopReason": stop}})


while True:
    message = read()
    method = message.get("method")
    if method == "initialize":
        send({"id": message["id"], "result": {
            "protocolVersion": 1,
            "agentCapabilities": {"loadSession": True},
            "authMethods": [{"id": "fake_login"}],
        }})
    elif method in ("session/new", "session/load"):
        if os.environ.get("FAKE_SIGNED_OUT"):
            send({"id": message["id"], "error": {"code": -32000, "message": "Authentication required"}})
        else:
            if method == "session/load":
                say("replayed history")
            send({"id": message["id"], "result": {"sessionId": "fake-session"}})
    elif method == "authenticate":
        send({"id": message["id"], "result": {}})
    elif method == "session/prompt":
        prompt(message)
