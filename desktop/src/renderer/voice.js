// Listening and speaking. Sets window.Voice. The sound goes to Bubble's own process and nowhere else.
(function () {
  const RATE = 16000;
  const seconds = (n) => Math.round(n * RATE);

  // MARK: Words

  /** Bare words in small letters with the place they start. Chinese and Japanese have no spaces, so there every sign counts. */
  function tokens(text) {
    const out = [];
    for (const m of String(text).matchAll(/[\u3040-\u9fff]|[^\s\u3040-\u9fff]+/gu)) {
      const word = m[0].replace(/[^\p{L}\p{N}\p{M}]/gu, '').toLowerCase();
      if (word) out.push({ word, at: m.index + m[0].search(/[\p{L}\p{N}]/u) });
    }
    return out;
  }
  const bare = (text) => tokens(text).map((t) => t.word).join(' ');
  const set = (words) => new Set(words.split(' '));

  const FILLERS = set('um uh erm hmm mm ähm äh');
  /** May stand around "stop" and "stop listening". */
  const POLITE = set('please can could would you okay ok hey bubble now also so alright thanks and then um uh bitte und dann');
  /** After one of these a sentence surely goes on. */
  const OPEN = set('and then to the a an of for with in on at my or but so that um uh like from about because und dann der die das ein eine zu mit oder aber');
  const STOPS = new Set(['stop', 'stop it', 'stop that', 'stop now', 'wait stop', 'no stop', 'cancel', 'cancel that', 'stopp', 'halt']);
  const ENDS = ['stop the call', 'end the call', 'stop call', 'end call', 'stop listening', 'hang up', 'stop talking'].map((p) => p.split(' '));

  /** "Stop", also after a sentence that was said before it. "Stop the music" is no such thing. */
  function isStop(text) {
    const alone = (part) => {
      let words = tokens(part).map((t) => t.word);
      if (words.length && words.every((w) => w === 'stop')) return true;
      while (words.length > 1 && POLITE.has(words[0])) words = words.slice(1);
      while (words.length > 1 && POLITE.has(words[words.length - 1])) words = words.slice(0, -1);
      return STOPS.has(words.join(' '));
    };
    if (alone(text)) return true;
    const last = String(text).split(/[.!?]+/).filter((s) => bare(s)).pop();
    return !!last && alone(last);
  }

  /** What was said before "stop listening", or null when the words don't end with that.
      "Tell Anna to end the call" doesn't: only a new sentence or "and then" may come before it. */
  function beforeEnd(text) {
    const all = tokens(text);
    while (all.length && POLITE.has(all[all.length - 1].word)) all.pop();
    for (const end of ENDS) {
      const from = all.length - end.length;
      if (from < 0 || !end.every((w, i) => all[from + i].word === w)) continue;
      const before = all.slice(0, from);
      const mark = text.slice(0, all[from].at).trimEnd().slice(-1);
      const last = before[before.length - 1]?.word;
      if (mark && !'.!?,;'.includes(mark) && !['then', 'okay', 'ok', 'please', 'bubble'].includes(last)) return null;
      while (before.length && POLITE.has(before[before.length - 1].word)) before.pop();
      if (!before.length) return '';
      const start = before[before.length - 1].at;
      return text.slice(0, start) + /^[^\s.!?,;]*/.exec(text.slice(start))[0];
    }
    return null;
  }

  /** The last word, or the mark after it, says that more is coming. */
  const goesOn = (text) => OPEN.has(tokens(text).pop()?.word) || /(?:\.\.\.|…|[,;:–-])\s*$/.test(text);
  /** Only "um", "and" or the name so far: nothing to do yet. */
  const saysNothing = (text) => tokens(text).every(({ word }) => OPEN.has(word) || FILLERS.has(word) || word === 'bubble' || word === 'hey');
  /** Without "um" in front. */
  function clean(text) {
    const first = tokens(text).find((t) => !FILLERS.has(t.word));
    return first ? text.slice(first.at) : '';
  }

  /** Puts two pieces of a long speech together. With `overlap` the same second of sound is in both, so its words come twice. */
  function join(a, b, overlap = false) {
    a = a.trim(); b = b.trim();
    if (!a || !b) return a || b;
    if (overlap) {
      const left = tokens(a), right = tokens(b);
      let best = null;
      // Either piece may have half a word at its edge, which is then left out.
      for (const [cutA, cutB] of [[0, 0], [1, 0], [0, 1], [1, 1]]) {
        const l = left.slice(0, left.length - cutA), r = right.slice(cutB);
        for (let n = Math.min(6, l.length, r.length); n > (best?.n || 0); n--) {
          if (l.slice(-n).every((t, i) => t.word === r[i].word)) { best = { n, l, r }; break; }
        }
      }
      if (best) {
        const rest = best.r[best.n];
        const lastWord = best.l[best.l.length - 1];
        const end = lastWord.at + /^\S*/.exec(a.slice(lastWord.at))[0].length;
        return rest ? `${a.slice(0, end).replace(/[.!?…]+$/, '')} ${b.slice(rest.at)}` : a.slice(0, end);
      }
    }
    return `${a} ${b}`;
  }

  /** How many of the first words heard are Bubble's own voice. Whisper may get one in four of them wrong. */
  function echoCount(heard, said) {
    if (!heard.length || !said.length) return 0;
    let row = new Array(said.length + 1).fill(0);
    let best = 0, place = 0;
    for (let j = 1; j <= heard.length; j++) {
      const next = [j];
      for (let i = 1; i <= said.length; i++) {
        const same = heard[j - 1] === said[i - 1];
        next[i] = Math.min(row[i - 1] + (same ? 0 : 1), row[i] + 1, next[i - 1] + 1);
        if (same && row[i - 1] <= j * 0.25) { best = j; place = i; }
      }
      row = next;
    }
    // The last word may be cut in half.
    if (best && best === heard.length - 1 && said[place]?.slice(0, 2) === heard[best].slice(0, 2)) best++;
    return best;
  }

  /** What is left of the words when Bubble's own voice is taken out. */
  function withoutEcho(text, recent) {
    const heard = tokens(text), words = heard.map((t) => t.word), said = recent.flat();
    // "Stop" always counts, unless Bubble has just said that word itself.
    const stop = words.includes('stop') && !said.includes('stop');
    const count = echoCount(words, said);
    if (count === words.length || (stop && count > words.indexOf('stop'))) return stop ? 'stop' : words.join('') === 'stop' ? text : '';
    return count > 2 ? text.slice(heard[count].at) : text;
  }

  // MARK: Sound

  /** Notices speech, also in a room that is never quite silent. One call for every small piece of sound. */
  class Gate {
    constructor() { this.floor = 0.02; this.loud = 0; this.open = false; }
    get line() { return Math.max(0.003, this.floor * (this.open ? 2 : 2.5)); }
    take(loudness, time) {
      // Falls quickly but not at once (a single empty piece says nothing), rises slowly, and never so far that speech is lost.
      this.floor = loudness < this.floor ? this.floor + (loudness - this.floor) * Math.min(1, time / 0.1) : this.floor * (1 + 0.25 * time);
      this.floor = Math.min(0.02, Math.max(1e-4, this.floor));
      const loud = loudness >= this.line;
      this.loud = loud ? this.loud + time : 0;
      // The click of a key is shorter than this.
      if (this.loud >= 0.039) this.open = true;
      return this.open && loud;
    }
    close() { this.open = false; this.loud = 0; }
  }

  function loudness(pcm, from = 0, to = pcm.length) {
    let sum = 0;
    for (let i = from; i < to; i++) sum += pcm[i] * pcm[i];
    return Math.sqrt(sum / Math.max(1, to - from)) / 32768;
  }

  /** Sound that grows piece by piece. */
  class Tape {
    constructor(start) { this.data = new Int16Array(seconds(4)); this.length = 0; if (start) this.add(start); }
    add(piece) {
      if (this.length + piece.length > this.data.length) {
        const more = new Int16Array(Math.max(this.data.length * 2, this.length + piece.length));
        more.set(this.data.subarray(0, this.length));
        this.data = more;
      }
      this.data.set(piece, this.length);
      this.length += piece.length;
    }
    cut(from, to = this.length) { return this.data.slice(Math.max(0, from), Math.min(to, this.length)); }
  }

  const BEFORE = seconds(0.5);     // Kept from before the first loud sound, so no syllable is lost.
  const AFTER = seconds(0.3);      // Kept after the last loud sound.
  const SHORT = seconds(0.25);     // This long a silence is worth a look at the words.
  const PAUSE = seconds(0.8);      // The end of a request.
  const LONG_PAUSE = seconds(2.2); // The same after "and", "to", "the".
  const LONGEST = seconds(25);     // Whisper hears 30 seconds at a time.
  const STEADY = seconds(2.5);     // Sound goes on, but no new words come: that is a fan, not speech.

  /** From pieces of sound to requests. All times are counted in sound, so a slow computer changes nothing.
      `write(pcm)` turns sound into words. `see(text, echo)` takes Bubble's own voice out. `heard(text, final)` gets the words. */
  class Session {
    constructor({ write, heard, failed = () => {}, see = (text) => text }) {
      Object.assign(this, { write, heard, failed, see });
      this.gate = new Gate();
      this.clock = 0;
      this.before = new Int16Array(0);
      this.waiting = [];     // Finished pieces of sound that still need their words.
      this.piece = 0;
      this.busy = false;
      this.started = -Infinity;
      this.gap = seconds(1);
      this.troubles = 0;
      this.ended = this.dead = false;
      this.finished = new Promise((done) => { this.done = done; });
      this.fresh();
    }

    /** Ready for the next request. */
    fresh() {
      this.text = '';        // Words of this request whose sound is gone already.
      this.overlap = false;  // The sound now on tape begins with the last second of the piece before.
      this.echo = false;
      this.rewind(null);
    }

    rewind(tape) {
      this.piece++;
      this.tape = tape;
      this.voiced = tape ? tape.length : 0;
      this.last = null;      // { text, upto }: the newest words for what is on tape.
      this.steady = null;
    }

    get quiet() { return this.tape ? this.tape.length - this.voiced : 0; }
    get known() { return this.voiced === 0 || (!!this.last && this.last.upto >= this.voiced); }

    push(sound, echo = false) {
      if (this.ended || this.dead) return 0;
      const level = loudness(sound);
      const loud = this.gate.take(level, sound.length / RATE);
      this.clock += sound.length;
      if (loud && this.tape && this.quiet >= PAUSE && !this.known) this.pauseHere();
      if (!this.tape) {
        const all = new Int16Array(this.before.length + sound.length);
        all.set(this.before);
        all.set(sound, this.before.length);
        this.before = all.length > BEFORE ? all.slice(all.length - BEFORE) : all;
        if (!loud) return level;
        this.rewind(new Tape(this.before));
        this.before = new Int16Array(0);
      } else {
        this.tape.add(sound);
        if (loud) this.voiced = this.tape.length;
      }
      if (loud && echo) this.echo = true;
      if (this.tape.length >= LONGEST) this.cutLong();
      this.step();
      return level;
    }

    /** The person speaks again before the words of the last request are known. That request is closed here. */
    pauseHere() {
      const { tape, voiced, piece } = this;
      this.waiting.push({ pcm: tape.cut(0, voiced + AFTER), piece, upto: voiced, pause: true, overlap: false });
      this.rewind(new Tape(tape.cut(tape.length - BEFORE)));
      this.voiced = 0;
    }

    /** Somebody talks for long without a pause: cut at the quietest moment, or keep a second twice. */
    cutLong() {
      const { tape, piece } = this;
      if (this.quiet >= SHORT && this.known) return;
      const wide = seconds(0.2);
      let at = 0, least = Infinity;
      for (let i = tape.length - seconds(10); i <= tape.length - seconds(1); i += seconds(0.05)) {
        const level = loudness(tape.data, i, i + wide);
        if (level < least) { least = level; at = i + wide / 2; }
      }
      const overlap = least >= this.gate.line;
      const voiced = this.voiced;
      this.waiting.push({ pcm: tape.cut(0, at), piece, upto: Infinity, pause: false, overlap });
      const from = overlap ? at - seconds(1) : at;
      this.rewind(new Tape(tape.cut(from)));
      this.voiced = Math.max(0, voiced - from);
    }

    /** Looks at what is known and decides: is the request over, and what needs its words next? */
    step() {
      if (this.dead) return;
      if (this.tape && !this.waiting.length && this.known) {
        const text = this.see(join(this.text, this.last?.text || '', this.overlap), this.echo);
        const urgent = isStop(text) || beforeEnd(text) !== null;
        const enough = urgent ? SHORT : goesOn(text) ? LONG_PAUSE : PAUSE;
        if (this.ended || this.quiet >= enough) this.close(text);
      }
      if (this.ended && !this.busy && !this.tape && !this.waiting.length) {
        if (this.text) this.close(this.see(this.text, this.echo));
        this.done();
        return;
      }
      if (this.busy) return;
      if (this.waiting.length) return this.work(this.waiting[0]);
      if (!this.tape || this.known) return;
      const since = this.clock - this.started;
      const unread = this.voiced - (this.last?.upto || 0);
      if (this.ended || (this.quiet >= SHORT && since >= seconds(0.5)) || (since >= this.gap && unread >= seconds(0.5))) {
        this.work({ pcm: this.tape.cut(0, this.voiced + AFTER), piece: this.piece, upto: this.voiced });
      }
    }

    /** Never two at once. */
    async work(job) {
      this.busy = true;
      this.started = this.clock;
      let text = null, trouble = null;
      try { text = String(await this.write(job.pcm) || ''); } catch (error) { trouble = error; }
      this.busy = false;
      if (this.dead) return;
      if (trouble) {
        // Once may be bad luck, and the sound is still here.
        if (++this.troubles < 2) return this.step();
        this.drop();
        this.failed(trouble.message);
        return;
      }
      this.troubles = 0;
      // At most about 40 % of the time goes into words that may still change. Noise without words gets even less.
      this.gap = Math.max(seconds(text ? 1 : 3), (this.clock - this.started) * 2.5);
      const first = this.waiting[0];
      if (first && first.piece === job.piece && job.upto >= first.upto) {
        this.waiting.shift();
        this.text = join(this.text, text, this.overlap);
        this.overlap = first.overlap;
        const seen = this.see(this.text, this.echo);
        if (first.pause && !goesOn(seen)) { this.say(seen, true); this.text = ''; this.echo = false; } else this.say(seen, false);
      } else if (job.piece === this.piece && this.tape) {
        this.last = { text, upto: job.upto };
        const seen = this.see(join(this.text, text, this.overlap), this.echo);
        if (this.quiet < PAUSE || goesOn(seen)) this.say(seen, false);
        const words = bare(seen);
        if (!words || this.steady?.words !== words) this.steady = { words, upto: job.upto };
        else if (!this.waiting.length && job.upto - this.steady.upto >= (goesOn(seen) ? 2 * STEADY : STEADY)) {
          // What came after these words stays on tape.
          const { tape, voiced } = this;
          const from = Math.max(0, job.upto - AFTER);
          this.say(seen, true);
          this.fresh();
          this.rewind(new Tape(tape.cut(from)));
          this.voiced = Math.max(0, voiced - from);
        }
      }
      this.step();
    }

    close(text) {
      if (this.tape) this.before = this.tape.cut(Math.max(this.voiced, this.tape.length - BEFORE));
      this.gate.close();
      this.fresh();
      this.say(text, true);
    }

    say(text, final) { if (!this.dead) this.heard(text.trim(), final); }

    /** No more sound. What was said still gets its words; the promise ends after the last of them. */
    finish() { this.ended = true; this.step(); return this.finished; }
    /** Forget everything. */
    drop() { this.dead = true; this.waiting = []; this.tape = null; this.before = new Int16Array(0); this.done(); }
  }

  // MARK: Reading aloud

  /** Only what is meant for the ears. */
  function forEars(text) {
    return text
      .replace(/!?\[([^\]]*)\]\([^)]*\)/g, '$1')
      .replace(/<?\b[\w.+-]+@[\w-]+(?:\.[\w-]+)+>?/g, 'the email address')
      .replace(/<?\b(?:https?:\/\/|www\.)[^\s>]*[^\s>.,;:!?)\]"'”’*_]>?/gi, 'the link')
      .replace(/\b(?:[a-z0-9-]+\.)+(?:com|org|net|io|ai|app|dev|co|de|uk|eu|fr|es|it|ch|at|info|gov|edu)\b(?:\/[^\s]*[^\s.,;:!?)\]"'”’*_])?/gi, 'the link')
      .replace(/^\s*(?:#{1,6}\s+|[-*•+]\s+|>\s*|\d+[.)]\s+)/, '')
      .replace(/^\s*\|?[\s:|-]+\|[\s:|-]*$/, '')
      .replace(/\s*\|\s*/g, ', ')
      .replace(/<\/?[a-z][^>]*>/gi, '')
      .replace(/[*`~]|(?<![A-Za-z0-9])_|_(?![A-Za-z0-9])/g, '')
      .replace(/\p{Emoji_Presentation}|\p{Extended_Pictographic}\uFE0F|[\uFE0F\u200D]/gu, '')
      .replace(/\s+/g, ' ').replace(/^[\s,]+|[\s,]+$/g, '');
  }

  /** Turns an answer that is still being written into sentences. `rest` is what has no end yet. */
  class Spoken {
    constructor() { this.taken = 0; this.code = false; }
    take(whole, final) {
      const found = [];
      let start = Math.min(this.taken, whole.length), i = start;
      const cut = (to, next = to) => { found.push(whole.slice(start, to)); start = i = next; };
      while (i < whole.length) {
        if (whole.startsWith('```', i)) { if (!this.code) cut(i, i + 3); else start = i = i + 3; this.code = !this.code; continue; }
        if (whole[i] === '`' && !final && i + 2 >= whole.length) break; // Two marks may still become three.
        if (this.code) { start = ++i; continue; }
        if (whole[i] === '\n') { cut(i, i + 1); continue; }
        if ('.!?…'.includes(whole[i])) {
          let end = i + 1;
          while (end < whole.length && '.!?…"\'”’)*_'.includes(whole[end])) end++;
          if (end < whole.length && /\s/.test(whole[end]) && !Spoken.goesOn(whole.slice(start, i))) cut(end); else i = end;
          continue;
        }
        if ('。！？'.includes(whole[i])) { cut(i + 1); continue; }
        i++;
      }
      if (final && !this.code && start < whole.length) cut(whole.length);
      this.taken = start;
      return found.map(forEars).filter((s) => /[\p{L}\p{N}]/u.test(s));
    }
    /** "1." and "Mr." don't end a sentence. */
    static goesOn(text) {
      const last = text.trim().split(/\s+/).pop() || '';
      return (/^\d+$/.test(last) && text.trim() === last) || /^(?:mr|mrs|ms|dr|st|vs|e\.g|i\.e|etc|approx|z\.b)$/i.test(last);
    }
  }

  const COMMON = {
    en: set('the and is you to of it i that was are have for with this not'),
    de: set('der die das und ist nicht ich du sie ein eine mit für auf es habe wurde'),
    fr: set('le les des et est vous je une pour dans pas que sur avec'),
    es: set('el los las y es una por para con que no se está del'),
    it: set('il gli e è una per con che non di sono della ho'),
  };
  function languageOf(text, own) {
    if (/[\u3040-\u30ff]/.test(text)) return 'ja';
    if (/[\uac00-\ud7af]/.test(text)) return 'ko';
    if (/[\u4e00-\u9fff]/.test(text)) return 'zh';
    if (/[\u0400-\u04ff]/.test(text)) return own === 'uk' ? 'uk' : 'ru';
    const words = tokens(text).map((t) => t.word);
    let best = '', most = 0;
    for (const [code, list] of Object.entries(COMMON)) {
      const n = words.filter((w) => list.has(w)).length + (code === own ? 0.5 : 0);
      if (n > most) { most = n; best = code; }
    }
    return most >= 1 ? best : 'en';
  }

  /** Reads with the computer's own voices only, one sentence at a time. */
  class Speaker {
    constructor({ synth, Utterance, language = 'en', changed = () => {}, now = Date.now }) {
      Object.assign(this, { synth, Utterance, changed, now });
      this.own = language.toLowerCase().split('-')[0];
      this.speaking = false;
      this.silentSince = -Infinity;
      this.recent = [];
      this.queue = [];
      this.whole = '';
      this.calledAt = -Infinity;
      this.left = false;
      this.synth?.getVoices(); // Asking makes the browser load the list.
    }

    get voices() { return (this.synth?.getVoices() || []).filter((v) => v.localService === true); }
    get can() { return !!this.Utterance && this.voices.length > 0; }

    voiceFor(text) {
      const wanted = languageOf(text, this.own);
      const fits = this.voices.filter((v) => v.lang.toLowerCase().split(/[-_]/)[0] === wanted);
      return fits.find((v) => v.default) || fits[0] || this.voices.find((v) => v.default) || this.voices[0];
    }

    /** Can be called again and again with the same answer as it grows: only what is new is said. */
    say(text) {
      text = String(text || '');
      if (!text.trim() || !this.can) return;
      const same = this.whole && text.startsWith(this.whole) && this.now() - this.calledAt < 5000;
      this.calledAt = this.now();
      // An answer that was cut off stays unsaid, also what is still being written of it.
      if (same && this.left) { this.whole = text; return; }
      if (!same) { this.quiet(); this.text = new Spoken(); this.left = false; }
      this.whole = text;
      this.text.take(text, false).forEach((s) => this.add(s));
      clearTimeout(this.tail);
      // The last words have no end yet. If nothing more comes, that was all.
      this.tail = setTimeout(() => this.text.take(this.whole, true).forEach((s) => this.add(s)), 500);
    }

    add(sentence) {
      this.queue.push(sentence);
      if (!this.speaking) { this.speaking = true; this.changed(true); this.next(); }
    }

    next() {
      clearTimeout(this.guard);
      const sentence = this.queue.shift();
      const voice = sentence && this.voiceFor(sentence);
      if (!voice) return this.finished();
      this.recent.push(tokens(sentence).map((t) => t.word));
      if (this.recent.length > 4) this.recent.shift();
      const one = new this.Utterance(sentence);
      one.voice = voice;
      one.lang = voice.lang;
      this.current = one; // Held here, or the browser may forget it and never tell when it ends.
      const over = () => { if (this.current === one) this.next(); };
      one.onend = one.onerror = over;
      // Some voices never say that they are done.
      this.guard = setTimeout(() => { if (this.current === one) { this.synth.cancel(); over(); } }, 8000 + sentence.length * 200);
      this.synth.speak(one);
    }

    finished() {
      this.current = null;
      this.queue = [];
      if (!this.speaking) return;
      this.speaking = false;
      this.silentSince = this.now();
      this.changed(false);
    }

    quiet() {
      clearTimeout(this.tail);
      clearTimeout(this.guard);
      const was = this.speaking;
      this.finished();
      if (was) this.synth.cancel();
    }

    hush() { this.left = true; this.quiet(); }
    /** Sound from the loudspeaker can still be in the room for a moment. */
    get near() { return this.speaking || this.now() - this.silentSince < 1000; }
  }

  // MARK: window.Voice

  function create(page) {
    const { bubble, navigator } = page;
    const handlers = {};
    const emit = (name, value) => (handlers[name] || []).forEach((fn) => { try { fn(value); } catch (error) { console.error(error); } });
    const speaker = new Speaker({
      synth: page.speechSynthesis, Utterance: page.SpeechSynthesisUtterance, language: navigator.language, changed: (on) => emit('speaking', on),
    });
    const patience = page.patience || 45_000;
    let mic = null;       // { stream, context, node, session }
    let starting = null;
    let turn = 0;         // Goes up with every start and stop, so an old start can't switch the microphone on late.
    let shown = '';
    let sentence = Promise.resolve();

    /** Only one piece of sound is being written down at any time, also right after stop and start. */
    function write(pcm) {
      const mine = sentence.then(async () => {
        const answer = await bubble.voice.transcribe(pcm.buffer);
        if (!answer?.ok) throw new Error(answer?.error || 'Bubble couldn’t write that down. Please say it again.');
        return answer.text;
      });
      sentence = mine.catch(() => {});
      return mine;
    }

    function show(text) { if (text !== shown) { shown = text; emit('text', { text, final: false }); } }

    function heard(session, text, final) {
      // Whoever starts talking gets silence.
      if (!saysNothing(text)) speaker.hush();
      if (!final) return show(clean(text));
      const before = beforeEnd(text);
      if (before !== null) {
        session.drop();
        if (mic?.session === session) off();
        text = before;
      }
      if (saysNothing(text)) return show('');
      shown = '';
      emit('text', { text: isStop(text) ? 'stop' : clean(text), final: true });
    }

    /** The microphone goes off now. */
    function off() {
      const old = mic;
      mic = null;
      turn++;
      if (!old) return null;
      clearInterval(old.watch);
      old.node.port.onmessage = null;
      old.stream.getTracks().forEach((track) => { track.onended = null; track.stop(); });
      old.context.close().catch(() => {});
      emit('level', 0);
      emit('state', false);
      return old.session;
    }

    async function open() {
      const mine = ++turn;
      const status = await bubble?.voice?.status().catch(() => null);
      if (!status) return { ok: false, why: 'Listening isn’t part of this copy of Bubble yet.' };
      if (!status.ready) return { ok: false, why: status.why || 'Bubble can’t listen yet.' };
      let stream, context;
      const giveUp = (why) => {
        stream?.getTracks().forEach((track) => track.stop());
        context?.close().catch(() => {});
        return { ok: false, why };
      };
      try {
        stream = await navigator.mediaDevices.getUserMedia({ audio: { channelCount: 1, echoCancellation: true, noiseSuppression: true, autoGainControl: true } });
        if (mine !== turn) return giveUp('');
        context = new page.AudioContext();
        await context.audioWorklet.addModule('mic-worklet.js');
        await context.resume();
      } catch (error) {
        return giveUp({
          NotAllowedError: 'Bubble isn’t allowed to use the microphone. Allow it in the computer’s privacy settings.',
          NotFoundError: 'No microphone was found.',
          NotReadableError: 'Another program is using the microphone.',
        }[error?.name] || 'The microphone couldn’t start.');
      }
      if (mine !== turn) return giveUp('');
      const session = new Session({
        write,
        heard: (text, final) => { here.idleSince = Date.now(); heard(session, text, final); },
        see: (text, echo) => (echo ? withoutEcho(text, speaker.recent) : text),
        failed: (why) => { if (mic?.session === session) off(); shown = ''; emit('problem', why); },
      });
      const source = context.createMediaStreamSource(stream);
      const node = new page.AudioWorkletNode(context, 'bubble-mic', { numberOfInputs: 1, numberOfOutputs: 1, channelCount: 1, channelCountMode: 'explicit' });
      const here = { stream, context, node, session, idleSince: Date.now() };
      let pieces = 0, top = 0;
      node.port.onmessage = ({ data }) => {
        top = Math.max(top, session.push(data, speaker.near));
        if (++pieces % 3) return;
        // Speech is mostly between -50 and -14 decibels.
        emit('level', Math.max(0, Math.min(1, (20 * Math.log10(top || 1e-6) + 50) / 36)));
        top = 0;
      };
      source.connect(node);
      node.connect(context.destination); // It gives out silence. Without this it wouldn't run.
      stream.getTracks().forEach((track) => { track.onended = () => { emit('problem', 'The microphone went away.'); voice.stop(); }; });
      // Listening ends only when the person ends it. This is for a microphone that was forgotten.
      here.watch = setInterval(() => { if (Date.now() - here.idleSince > 600_000) voice.drop(); }, 5000);
      mic = here;
      shown = '';
      speaker.hush();
      emit('state', true);
      // Silence makes the engine ready while the person begins to speak.
      write(new Int16Array(1600)).catch((error) => { if (mic === here) { voice.drop(); emit('problem', error.message); } });
      return { ok: true, why: '' };
    }

    const voice = {
      get listening() { return !!mic; },
      get canSpeak() { return speaker.can; },
      start() {
        if (mic) return Promise.resolve({ ok: true, why: '' });
        starting ||= open().finally(() => { starting = null; });
        return starting;
      },
      /** Ends after the last words were given out, or when there were none. Never waits for ever. */
      async stop() {
        const session = off();
        if (!session) return;
        let timer;
        const late = new Promise((done) => { timer = setTimeout(() => done(true), patience); });
        const tooLate = await Promise.race([session.finish(), late]);
        clearTimeout(timer);
        if (tooLate !== true) return;
        session.drop();
        shown = '';
        emit('problem', 'Writing that down took too long. Please say it again.');
      },
      drop() { off()?.drop(); show(''); },
      on(name, fn) { (handlers[name] ||= []).push(fn); },
      say: (text) => speaker.say(text),
      hush: () => speaker.hush(),
    };
    return voice;
  }

  const parts = { tokens, isStop, beforeEnd, goesOn, saysNothing, clean, join, echoCount, withoutEcho, Gate, Tape, Session, forEars, Spoken, Speaker, languageOf, loudness, create, RATE };
  if (typeof module === 'object' && module.exports) module.exports = parts;
  else window.Voice = create(window);
})();
