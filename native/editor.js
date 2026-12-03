// Copyright 2026, GenieTerm. Apache-2.0.
import * as monaco from "monaco-editor";

const post = (message) => window.webkit.messageHandlers.editor.postMessage(message);
window.MonacoEnvironment = {
  async getWorker(_, label) {
    const workers = {
      typescript: "typescript", javascript: "typescript", json: "json",
      css: "css", less: "css", scss: "css", html: "html", handlebars: "html", razor: "html",
    };
    const name = workers[label] || "common";
    const response = await fetch("genie-editor://assets/" + name + ".js");
    if (!response.ok) throw new Error("Cannot load " + name + " worker.");
    const url = URL.createObjectURL(await response.blob());
    const worker = new Worker(url, { name });
    worker.addEventListener("message", () => URL.revokeObjectURL(url), { once: true });
    return worker;
  },
};

window.mountEditor = (text, name, options, start, end) => {
  const uri = monaco.Uri.from({ scheme: "inmemory", path: "/" + name });
  const model = monaco.editor.createModel(text, undefined, uri);
  const value = () => model.getValue(undefined, true);
  if (value() !== text) return false;
  const media = matchMedia("(prefers-color-scheme: dark)");
  const theme = () => media.matches ? "vs-dark" : "vs";
  media.addEventListener("change", () => monaco.editor.setTheme(theme()));
  const motion = matchMedia("(prefers-reduced-motion: reduce)");
  const editor = monaco.editor.create(document.getElementById("editor"), {
    model, theme: theme(), ...options, automaticLayout: true, scrollBeyondLastLine: false,
    smoothScrolling: !motion.matches, scrollbar: { verticalScrollbarSize: 10, horizontalScrollbarSize: 10, useShadows: false },
    copyWithSyntaxHighlighting: false, links: false, unicodeHighlight: { ambiguousCharacters: false, nonBasicASCII: false },
  });
  motion.addEventListener("change", () => editor.updateOptions({ smoothScrolling: !motion.matches }));
  let composing = false;
  let sequence = 0;
  let prefix = text.startsWith("\uFEFF") ? 1 : 0;
  editor.onDidCompositionStart(() => { composing = true; });
  editor.onDidCompositionEnd(() => { composing = false; });
  editor.onDidChangeModelContent(event => {
    sequence++;
    if (event.isFlush || event.isEolChange) {
      const text = value();
      prefix = text.length - model.getValueLength();
      post({ sequence, text });
      return;
    }
    post({ sequence, changes: event.changes.map(change => ({
      offset: change.rangeOffset + prefix, length: change.rangeLength, text: change.text,
    })) });
  });
  editor.addCommand(monaco.KeyMod.CtrlCmd | monaco.KeyCode.KeyS, () => post({ save: true }));
  const selection = monaco.Range.fromPositions(model.getPositionAt(start - prefix), model.getPositionAt(end - prefix));
  editor.setSelection(selection);
  editor.revealRangeInCenterIfOutsideViewport(selection);
  window.editor = editor;
  window.snapshot = freeze => {
    if (composing) return null;
    if (freeze) editor.updateOptions({ readOnly: true });
    const range = editor.getSelection();
    return { text: value(), sequence, start: model.getOffsetAt(range.getStartPosition()) + prefix,
      end: model.getOffsetAt(range.getEndPosition()) + prefix };
  };
  return true;
};
