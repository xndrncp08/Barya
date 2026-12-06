// Extracts the text of a PDF on this device. PDF.js loads only when a statement is chosen, and the file
// itself never leaves the browser.
export async function pdfText(file: File) {
  const pdfjs = await import("pdfjs-dist");
  if (!pdfjs.GlobalWorkerOptions.workerPort) {
    pdfjs.GlobalWorkerOptions.workerPort = new Worker(new URL("pdfjs-dist/build/pdf.worker.min.mjs", import.meta.url), { type: "module" });
  }
  const task = pdfjs.getDocument({ data: new Uint8Array(await file.arrayBuffer()) });
  try {
    const document = await task.promise;
    if (document.numPages > 10) throw new Error("Choose a pay statement of up to 10 pages.");
    const pages: string[] = [];
    for (let number = 1; number <= document.numPages; number++) {
      const content = await (await document.getPage(number)).getTextContent();
      // Statement rows are rebuilt from position: items sharing a baseline form one line, left to right.
      const items = content.items.flatMap((item) => "str" in item && item.str.trim() ? [{ text: item.str.trim(), x: item.transform[4], y: item.transform[5] }] : [])
        .sort((a, b) => b.y - a.y || a.x - b.x);
      const lines: { y: number; parts: typeof items }[] = [];
      for (const item of items) {
        const line = lines.at(-1);
        if (line && Math.abs(line.y - item.y) < 3) line.parts.push(item);
        else lines.push({ y: item.y, parts: [item] });
      }
      pages.push(lines.map(({ parts }) => parts.sort((a, b) => a.x - b.x).map(({ text }) => text).join(" ")).join("\n"));
    }
    return pages.join("\n");
  } finally {
    await task.destroy();
  }
}
