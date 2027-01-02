// Runs one of the shader tools (scenec, flutter_scene_tint) in a web worker.
// shader_tools.dart starts it as a module worker.
//
// The tools are command line programs built to WebAssembly. Each job writes
// its files into the instance's memory, runs the program, and reads the
// files it wrote back.
//
//   {type: 'start', module, files}              files kept between jobs
//   {id, files, args, outputs}                  a job
//   {id, code, log, outputs: {path: bytes}}     its answer
let create;
let shared = {};
let instance;
let log = [];

function write(tool, files) {
  for (const [path, content] of Object.entries(files)) {
    tool.FS.mkdirTree(path.slice(0, path.lastIndexOf('/')) || '/');
    tool.FS.writeFile(path, content);
  }
}

async function instantiate() {
  const tool = await create({
    print: (line) => log.push(line),
    printErr: (line) => log.push(line),
  });
  write(tool, shared);
  return tool;
}

async function run({ id, files, args, outputs }) {
  log = [];
  let code = 1;
  const read = {};
  try {
    instance ??= await instantiate();
    write(instance, files);
    code = instance.callMain(args);
    if (code === 0) {
      for (const path of outputs) read[path] = instance.FS.readFile(path);
    }
    for (const path of [...Object.keys(files), ...outputs]) {
      if (instance.FS.analyzePath(path).exists) instance.FS.unlink(path);
    }
  } catch (error) {
    // The program gave up in the middle, so its memory cannot be used again.
    instance = undefined;
    code = 1;
    log.push(String(error?.message ?? error));
  }
  postMessage(
    { id, code, log: log.join('\n'), outputs: read },
    Object.values(read).map((bytes) => bytes.buffer),
  );
}

let queue = Promise.resolve();
onmessage = ({ data }) => {
  queue = queue.then(async () => {
    if (data.type !== 'start') return run(data);
    try {
      shared = data.files;
      ({ default: create } = await import(data.module));
      instance = await instantiate();
      postMessage({ id: data.id, code: 0, log: '', outputs: {} });
    } catch (error) {
      postMessage({ id: data.id, code: 1, log: String(error?.message ?? error), outputs: {} });
    }
  });
};
