// The editor, or only what draws diagrams for notes.
if (location.hash === "#draw") Object.assign(window, { drawing: import("./draw") });
else void import("./editor");
