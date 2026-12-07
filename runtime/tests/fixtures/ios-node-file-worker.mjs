// Synthetic scopes live entirely inside the caller's authorized test directory.
// Keep inherited product preloads; never disable the active host sandbox.
import { workerData } from 'node:worker_threads';
const { installNodeWorkerPaths } = await import(workerData.pathsModule);
installNodeWorkerPaths(workerData.config);
await import('data:text/javascript;base64,' + Buffer.from(workerData.source).toString('base64'));
