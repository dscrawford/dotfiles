export function lastReply(events) {
  const messages = new Map();
  for (const event of events) {
    if (event.type === "TEXT_MESSAGE_START") {
      messages.delete(event.messageId);
      messages.set(event.messageId, { role: event.role, text: "" });
    } else if (event.type === "TEXT_MESSAGE_CONTENT") {
      const message = messages.get(event.messageId) ?? { role: "assistant", text: "" };
      messages.set(event.messageId, { ...message, text: message.text + (event.delta ?? "") });
    }
  }
  const replies = [...messages.values()].filter((m) => m.role === "assistant" && m.text.trim());
  return replies.at(-1)?.text.trim() ?? "";
}
