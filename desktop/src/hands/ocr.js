'use strict';
// Words on a picture, with their places. Everything (engine and English data)
// is read from local files: nothing is ever fetched from the network.
const fs = require('fs');
const path = require('path');

const DATA = 'eng.traineddata.gz';
const LIMIT = 20000;
let workerPromise = null;
let queue = Promise.resolve();

function dataDir() {
  // In development Electron also has a resourcesPath, so look for the file.
  const packaged = path.join(process.resourcesPath || '', 'tessdata');
  if (process.resourcesPath && fs.existsSync(path.join(packaged, DATA))) return packaged;
  return path.join(__dirname, '..', '..', 'tessdata');
}

function getWorker() {
  if (workerPromise) return workerPromise;
  const dir = dataDir();
  if (!fs.existsSync(path.join(dir, DATA))) {
    return Promise.reject(Object.assign(new Error('The text reading data is missing from this copy of Bubble.'), { noTool: true }));
  }
  const { createWorker } = require('tesseract.js');
  workerPromise = createWorker('eng', 1, {
    langPath: dir,
    cachePath: dir,
    cacheMethod: 'none',
    gzip: true,
    // In a packaged app the worker runs from real files beside the archive, not from inside it.
    workerPath: real(require.resolve('tesseract.js/src/worker-script/node/index.js')),
    corePath: real(path.dirname(require.resolve('tesseract.js-core/package.json'))),
    errorHandler: () => {}, // failures also reject the call itself
  }).catch((err) => {
    workerPromise = null;
    throw new Error(`Could not start text reading: ${err && err.message ? err.message : err}`);
  });
  return workerPromise;
}

/** `rectangle`: {left, top, width, height}, to read only that part. */
async function recognize(png, rectangle) {
  const worker = await getWorker();
  let timer;
  const late = new Promise((_, reject) => { timer = setTimeout(() => reject(new Error('Reading the picture took too long.')), LIMIT); });
  let data;
  try {
    ({ data } = await Promise.race([worker.recognize(png, rectangle ? { rectangle } : {}, { blocks: true }), late]));
  } catch (err) {
    // A stuck or broken reader is replaced by a new one next time.
    close().catch(() => {});
    throw err;
  } finally { clearTimeout(timer); }
  const out = [];
  for (const block of data.blocks || []) {
    for (const paragraph of block.paragraphs || []) {
      for (const line of paragraph.lines || []) {
        for (const word of line.words || []) {
          const text = (word.text || '').trim();
          if (!text) continue;
          const b = word.bbox;
          out.push({ text, line: (line.text || '').trim(), x: b.x0, y: b.y0, w: b.x1 - b.x0, h: b.y1 - b.y0, confidence: Math.round(word.confidence) });
        }
      }
    }
  }
  return out;
}

// One picture at a time. `info.waited`: how long this one stood in line.
function words(pngBuffer, rectangle, info = {}) {
  const from = Date.now();
  const job = queue.then(() => { info.waited = Date.now() - from; return recognize(pngBuffer, rectangle); });
  queue = job.catch(() => {});
  return job;
}

/** Starts the reader ahead of the first picture. */
const warm = () => { getWorker().catch(() => {}); };

async function close() {
  const pending = workerPromise;
  workerPromise = null;
  if (pending) await pending.then((w) => w.terminate(), () => {});
}

function real(file) { return file.replace(`app.asar${path.sep}`, `app.asar.unpacked${path.sep}`); }

module.exports = { words, warm, close };
