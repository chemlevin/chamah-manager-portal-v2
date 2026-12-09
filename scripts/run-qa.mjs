import { spawn } from 'node:child_process';

const update = process.argv.includes('--update');
function run(command, args) {
  return new Promise((resolve) => {
    const child = spawn(command, args, { stdio: 'inherit', shell: false });
    child.on('error', (error) => {
      console.error(error.message);
      resolve(1);
    });
    child.on('close', (code) => resolve(code ?? 1));
  });
}

let code = await run(process.execPath, ['scripts/build.mjs']);
if (code === 0) {
  const args = ['node_modules/@playwright/test/cli.js', 'test'];
  if (update) args.push('--update-snapshots');
  code = await run(process.execPath, args);
}
await run(process.execPath, ['tests/report.mjs']);
process.exit(code);
