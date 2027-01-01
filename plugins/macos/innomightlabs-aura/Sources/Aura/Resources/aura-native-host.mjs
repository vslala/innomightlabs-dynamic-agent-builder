// Started by the browser when Aura's extension connects to it. It passes the bytes, both ways, to the
// Aura browser host that started this browser, on the socket named in the browser's environment.
import { connect } from 'node:net';

const path = process.env.AURA_BROWSER_SOCKET;
// A browser Aura did not start has nobody to talk to.
if (!path) process.exit(0);
const socket = connect(path);
process.stdin.pipe(socket);
socket.pipe(process.stdout);
socket.on('error', () => process.exit(1));
socket.on('close', () => process.exit(0));
process.stdin.on('end', () => process.exit(0));
