const { execFileSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');

const [destination] = process.argv.slice(2);
if (!destination) {
  console.error('Usage: node wa2_smoke_fixture.cjs /path/to/new-fixture-folder');
  process.exit(2);
}
fs.mkdirSync(destination);

function words(values) {
  const bytes = Buffer.alloc(values.length * 4);
  values.forEach((value, index) => bytes.writeUInt32LE(value, index * 4));
  return bytes;
}

function write(file, ...parts) {
  const target = path.join(destination, file);
  fs.mkdirSync(path.dirname(target), { recursive: true });
  fs.writeFileSync(target, Buffer.concat(parts.map((part) => Buffer.from(part))));
}

const commands = [
  ['SEP', [3, 3, 3, 3, 3, 3]],
  ['SEW', [3, 3]],
  ['SetGameFlag', [3, 3]],
  ['SetMovie', [5, 3]],
];
const strings = ['teaser'];
function commandRecord([name, argumentTypes]) {
  const record = Buffer.alloc(120);
  record.write(name, 'ascii');
  record[32] = argumentTypes.length;
  record[36] = 3;
  record.set(argumentTypes, 40);
  return Buffer.concat([record, Buffer.alloc(argumentTypes.length, ',')]);
}

function call(command, ...args) {
  return [...args.flatMap((arg) => typeof arg === 'string' ? [3, strings.indexOf(arg)] : [5, 3, arg]),
    4, 193 + commands.findIndex(([name]) => name === command), 6, 30];
}

write('WA2.exe', '');
write('BGM.PAK', 'LAC\0');
write('script.pak', 'KCAP', words([0, 0, 0]));
write('script/LFScriptFuncEx.fnc', words([193]), ...commands.map(commandRecord));
write('script/Global.vrb', '3,Flag,0\n');
write('script/1001.txt', strings.join(',') + ',');
write('script/1001.bnr', 'LSCR', words([20, 1, 0, 28, 0, 0,
  ...call('SEP', 0, 1, 0, 0, 192, 0),
  ...call('SEW', 0, 1),
  ...call('SetGameFlag', 10, 23),
  ...call('SetMovie', 'teaser', 201),
  ...call('SetGameFlag', 11, 42),
  0, 1, 0, 0,
]));

function ffmpeg(output, ...args) {
  execFileSync('ffmpeg', ['-hide_banner', '-loglevel', 'error', ...args, output]);
}
const scratch = fs.mkdtempSync(path.join(destination, 'media-'));
try {
  const ogg = path.join(scratch, 'tone.ogg');
  ffmpeg(ogg, '-f', 'lavfi', '-i', 'sine=frequency=440:duration=1.2',
    '-ac', '2', '-c:a', 'vorbis', '-strict', 'experimental');
  const tone = fs.readFileSync(ogg);
  const name = Buffer.alloc(24);
  name.write('se_0001.ogg', 'ascii');
  write('se.pak', 'KCAP', words([0, 0, 1, 0]), name,
    words([0, tone.length, 60, tone.length]), tone);
  ffmpeg(path.join(destination, 'teaser0.pak'), '-f', 'lavfi', '-i',
    'color=c=green:s=160x120:r=15:d=3', '-f', 'lavfi', '-i',
    'sine=frequency=660:duration=3', '-c:v', 'wmv2', '-c:a', 'wmav2',
    '-shortest', '-f', 'asf');
} finally {
  fs.rmSync(scratch, { recursive: true });
}

const flags = Buffer.concat([Buffer.from('LTTTSYS1'),
  words([1, 1024, ...Array.from({ length: 1024 }, (_, index) => index === 18 ? 7 : 0)])]);
let checksum = 2166136261;
for (const byte of flags) checksum = Math.imul(checksum ^ byte, 16777619) >>> 0;
write('savedata/wa2/sysflags.bin', flags, words([checksum]));
