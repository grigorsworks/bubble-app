'use strict';
// An AppImage puts its own folders first in these; the system's programs must not load libraries from there.
function cleanEnv(from = process.env) {
  const env = { ...from };
  const own = env.APPDIR;
  if (own) {
    for (const key of ['LD_LIBRARY_PATH', 'PATH', 'XDG_DATA_DIRS', 'GSETTINGS_SCHEMA_DIR', 'GI_TYPELIB_PATH', 'PYTHONPATH']) {
      if (env[key] === undefined) continue;
      const kept = env[key].split(':').filter((d) => d && !d.startsWith(own)).join(':');
      if (kept) env[key] = kept; else delete env[key];
    }
    if ((env.PYTHONHOME || '').startsWith(own)) delete env.PYTHONHOME;
  }
  // xdotool and wtype read their text in the language setting of the system; without UTF-8, é stops them.
  if (process.platform !== 'win32' && !/utf-?8/i.test(env.LC_ALL || env.LC_CTYPE || env.LANG || '')) env.LC_ALL = 'C.UTF-8';
  return env;
}
module.exports = { cleanEnv };
