// tests/pi-mock-model.mjs -- a scripted model endpoint for driving pi without a
// provider login (used by tests/test-pi-guard-herdr-live.sh, inside the cage).
//   node pi-mock-model.mjs PORT
// Speaks the OpenAI chat-completions stream. A user message `CALL {"name":..,"args":..}`
// is answered with that one tool call; the tool's result comes back as the reply
// `RESULT <text>`. Any other user message is answered `ECHO <message>`.
import http from "node:http";

const text = (c) => (typeof c === "string" ? c : (c ?? []).map((p) => p.text ?? "").join(""));

http
  .createServer((req, res) => {
    let body = "";
    req.on("data", (d) => (body += d)).on("end", () => {
      const last = JSON.parse(body || "{}").messages?.at(-1);
      const said = text(last?.content);
      const call = last?.role === "user" && said.startsWith("CALL ") ? JSON.parse(said.slice(5)) : undefined;
      const send = (choice) =>
        res.write(`data: ${JSON.stringify({ id: "m", object: "chat.completion.chunk", created: 1, model: "m", choices: [{ index: 0, ...choice }] })}\n\n`);
      res.writeHead(200, { "content-type": "text/event-stream" });
      if (call) {
        const fn = { name: call.name, arguments: JSON.stringify(call.args) };
        send({ delta: { role: "assistant", tool_calls: [{ index: 0, id: "c1", type: "function", function: fn }] } });
        send({ delta: {}, finish_reason: "tool_calls" });
      } else {
        send({ delta: { role: "assistant", content: `${last?.role === "tool" ? "RESULT" : "ECHO"} ${said}` } });
        send({ delta: {}, finish_reason: "stop" });
      }
      res.end("data: [DONE]\n\n");
    });
  })
  .listen(Number(process.argv[2]), "127.0.0.1");
