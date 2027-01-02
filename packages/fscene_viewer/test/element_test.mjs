#!/usr/bin/env node
// Loads <fscene-viewer> in headless Chrome, drives it, and checks its events
// and its JavaScript API.
//
//   node test/element_test.mjs [--backend webgl2|webgpu] [--model <file.glb>]
//       [--screenshot <dir>] [--flag=--some-chrome-flag ...]
//
// Needs dist/, which tool/build.dart writes.
import assert from 'node:assert/strict';
import { cpSync, existsSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { openPage, serve } from '../../../tools/standalone_web/page_driver.mjs';

const here = dirname(fileURLToPath(import.meta.url));
const options = { backend: 'webgl2', model: join(here, '../../../examples/assets_src/dash.glb'), flags: [] };
for (let i = 2; i < process.argv.length; i++) {
  const arg = process.argv[i];
  if (arg.startsWith('--flag=')) options.flags.push(arg.slice(7));
  else options[arg.slice(2)] = process.argv[++i];
}

const site = mkdtempSync(join(tmpdir(), 'fscene_viewer_'));
cpSync(join(here, '../dist'), join(site, 'dist'), { recursive: true });
cpSync(join(here, 'element.html'), join(site, 'test/element.html'));
cpSync(options.model, join(site, 'test/model.glb'));

const server = await serve(site);
const page = await openPage({ width: 800, height: 600, flags: options.flags });
const viewer = `document.querySelector('#viewer')`;
const shot = async (name) => {
  if (!options.screenshot) return;
  writeFileSync(join(options.screenshot, `${name}_${options.backend}.png`), await page.screenshot());
};
const camera = () => page.evaluate(`${viewer}.camera`);
// Waits for the camera to stop, which ends the events.
const settled = async () => {
  let before;
  for (let i = 0; i < 100; i++) {
    const now = JSON.stringify(await camera());
    if (now === before) return JSON.parse(now);
    before = now;
    await page.wait(150);
  }
  throw new Error('The camera never settled.');
};

let failed = 0;
async function check(name, body) {
  try {
    await body();
    console.log(`ok    ${name}`);
  } catch (error) {
    failed++;
    console.log(`FAIL  ${name}\n${error.stack ?? error}`);
  }
}

try {
  await page.goto(`${server.url}/test/element.html?backend=${options.backend}`);
  await page.until(`seen.load.length + seen.error.length`, 'the load event');

  await check('loads the model and says what it offers', async () => {
    assert.deepEqual(await page.evaluate('seen.error'), []);
    const [load] = await page.evaluate('seen.load');
    assert.ok(Array.isArray(load.variants));
    assert.ok(load.animations.length > 0);
    assert.equal(await page.evaluate(`${viewer}.loaded`), true);
  });
  await check('reports the download', async () => {
    const progress = await page.evaluate('seen.progress.map((p) => p.fraction)');
    assert.equal(progress.at(-1), 1);
  });
  await shot('loaded');

  await check('starts from the camera attribute', async () => {
    const { azimuth, elevation, distance, target } = await camera();
    assert.ok(Math.abs(azimuth) < 1e-6);
    assert.ok(Math.abs(elevation - 10) < 1e-6);
    assert.ok(distance > 0);
    assert.equal(target.length, 3);
  });

  await check('draws the model', async () => {
    // Read back through the API, so the check covers capture as well.
    const colors = await page.evaluate(`(async () => {
      const bitmap = await createImageBitmap(await ${viewer}.capture());
      const canvas = new OffscreenCanvas(bitmap.width, bitmap.height);
      const context = canvas.getContext('2d');
      context.drawImage(bitmap, 0, 0);
      const { data } = context.getImageData(0, 0, bitmap.width, bitmap.height);
      const seen = new Set();
      let clear = 0;
      for (let i = 0; i < data.length; i += 4) {
        if (data[i + 3] === 0) clear++;
        seen.add((data[i] >> 3) << 10 | (data[i + 1] >> 3) << 5 | data[i + 2] >> 3);
      }
      return [seen.size, clear / (data.length / 4)];
    })()`);
    assert.ok(colors[0] > 100, `only ${colors[0]} colors`);
    assert.ok(colors[1] > 0.1, 'the background is not transparent');
  });

  await check('shows the hotspot that faces the camera', async () => {
    const shown = (id) => page.evaluate(
      `document.querySelector('${id}').checkVisibility({ visibilityProperty: true })`);
    assert.equal(await shown('#front'), true);
    assert.equal(await shown('#back'), false);
    const box = await page.evaluate(`(() => {
      const box = document.querySelector('#front').getBoundingClientRect();
      return [box.x + box.width / 2, box.y + box.height / 2];
    })()`);
    assert.ok(box[0] > 0 && box[0] < 600 && box[1] > 0 && box[1] < 400);
  });

  await check('a drag orbits and sends camera-change', async () => {
    const before = await settled();
    await page.evaluate(`seen['camera-change'].length = 0`);
    await page.drag([200, 200], [300, 200]);
    const after = await settled();
    assert.ok(after.azimuth < before.azimuth - 10, `${before.azimuth} to ${after.azimuth}`);
    const changes = await page.evaluate(`seen['camera-change']`);
    assert.ok(changes.length > 1);
    assert.ok(Math.abs(changes.at(-1).azimuth - after.azimuth) < 1);
  });

  await check('a plain wheel scrolls the page and one with Control zooms', async () => {
    const before = await settled();
    await page.wheel(300, 200, 120);
    await page.until('scrollY > 0', 'the page to scroll');
    assert.ok(Math.abs((await settled()).distance - before.distance) < 1e-6);
    await page.evaluate('scrollTo(0, 0)');
    await page.wheel(300, 200, -240, 2);
    assert.ok((await settled()).distance < before.distance);
    assert.equal(await page.evaluate('scrollY'), 0);
  });

  await check('a sideways touch orbits', async () => {
    await page.send('Emulation.setTouchEmulationEnabled', { enabled: true });
    const before = await settled();
    await page.touch([[200, 200], [215, 201], [240, 202], [280, 203], [320, 204]]);
    const after = await settled();
    await page.send('Emulation.setTouchEmulationEnabled', { enabled: false });
    assert.ok(Math.abs(after.azimuth - before.azimuth) > 5);
    assert.equal(await page.evaluate('scrollY'), 0);
  });

  await check('a resize redraws at the new size', async () => {
    const before = await camera();
    await page.evaluate(`${viewer}.style.width = '300px'`);
    await page.until(
      `${viewer}.shadowRoot.querySelector('canvas').width === 300 * devicePixelRatio`,
      'the canvas to take the new size', 5000);
    assert.ok((await camera()).distance > before.distance);
    await page.evaluate(`${viewer}.style.width = ''`);
    await page.wait(200);
  });

  await check('a hotspot with a camera flies there', async () => {
    await page.evaluate(`${viewer}.jumpTo({ azimuth: 0, elevation: 10 })`);
    await settled();
    await page.evaluate(`document.querySelector('#back').click()`);
    const { azimuth } = await settled();
    assert.ok(Math.abs(Math.abs(azimuth) - 180) < 1, `${azimuth}`);
  });

  await check('pick finds the model and misses the background', async () => {
    await page.evaluate(`${viewer}.reframe()`);
    await settled();
    const hit = await page.evaluate(`${viewer}.pick(300, 200)`);
    assert.equal(hit?.position.length, 3);
    assert.equal(hit.normal.length, 3);
    assert.equal(await page.evaluate(`${viewer}.pick(2, 2)`), null);
  });

  await check('animations play and stop', async () => {
    const [name] = await page.evaluate(`${viewer}.animations`);
    assert.equal(await page.evaluate(`${viewer}.play(${JSON.stringify(name)})`), true);
    assert.equal(await page.evaluate(`${viewer}.playing`), name);
    await page.evaluate(`${viewer}.stop()`);
    assert.equal(await page.evaluate(`${viewer}.playing`), null);
    assert.equal(await page.evaluate(`${viewer}.play('no such animation')`), false);
  });

  await check('auto-rotate turns the camera after its delay', async () => {
    await page.evaluate(`${viewer}.setAttribute('auto-rotate-delay', '100')`);
    await page.evaluate(`${viewer}.autoRotate = true`);
    const before = await camera();
    await page.wait(1500);
    const after = await camera();
    await page.evaluate(`${viewer}.autoRotate = false`);
    assert.notEqual(after.azimuth, before.azimuth);
    await settled();
  });

  await check('exports the model as a glb and a usdz', async () => {
    const magics = await page.evaluate(`(async () => {
      const out = [];
      for (const format of ['glb', 'usdz']) {
        const blob = await ${viewer}.exportModel(format);
        out.push([String.fromCharCode(...new Uint8Array(await blob.slice(0, 4).arrayBuffer())), blob.size]);
      }
      return out;
    })()`);
    assert.equal(magics[0][0], 'glTF');
    assert.equal(magics[1][0], 'PK\x03\x04');
    assert.ok(magics.every(([, size]) => size > 1000));
  });

  // dist/ has the shader compilers only when tool/build.dart was given them.
  if (existsSync(join(here, '../dist/shader_tools'))) {
    const flat = (rgb) => `material { name: "Flat", shading_model: unlit }
      fragment { void Surface(inout MaterialInputs material) {
        material.base_color = vec4(${rgb}, 1.0);
      } }`;
    const middle = () => page.evaluate(`(async () => {
      const bitmap = await createImageBitmap(await ${viewer}.capture());
      const context = new OffscreenCanvas(bitmap.width, bitmap.height).getContext('2d');
      context.drawImage(bitmap, 0, 0);
      return [...context.getImageData(bitmap.width / 2, bitmap.height / 2, 1, 1).data];
    })()`);
    await check('draws a material compiled in the page', async () => {
      assert.ok(!server.requests.some((path) => path.includes('shader_tools')),
        'the compilers were fetched before they were asked for');
      const before = await middle();
      await page.evaluate(`${viewer}.setMaterial(${JSON.stringify(flat('0.0, 1.0, 0.0'))})`);
      await page.wait(300);
      const green = await middle();
      assert.ok(green[1] > 150 && green[0] < 100 && green[2] < 100, `${green}`);
      await page.evaluate(`${viewer}.setMaterial(${JSON.stringify(flat('1.0, 0.0, 0.0'))})`);
      await page.wait(300);
      const red = await middle();
      assert.ok(red[0] > 150 && red[1] < 100 && red[2] < 100, `${red}`);
      await shot('material');
      await page.evaluate(`${viewer}.setMaterial(null)`);
      await page.wait(300);
      assert.deepEqual(await middle(), before);
    });
    await check('follows an edit that makes the material lit', async () => {
      const lit = (rgb) => `material { name: "Flat", shading_model: lit }
        fragment { void Surface(inout MaterialInputs material) {
          material.base_color = vec4(0.0, 0.0, 0.0, 1.0);
          material.emissive = vec3(${rgb});
        } }`;
      const draw = async (source) => {
        await page.evaluate(`${viewer}.setMaterial(${JSON.stringify(source)})`);
        await page.wait(300);
        return middle();
      };
      await draw(flat('1.0, 0.0, 0.0'));
      const green = await draw(lit('0.0, 1.0, 0.0'));
      assert.ok(green[1] > 150 && green[0] < 110, `${green}`);
      const blue = await draw(lit('0.0, 0.0, 1.0'));
      assert.ok(blue[2] > 150 && blue[1] < 110, `${blue}`);
      await page.evaluate(`${viewer}.setMaterial(null)`);
    });
    await check('says what is wrong with a material', async () => {
      const problem = (source) => page.evaluate(
        `${viewer}.setMaterial(${JSON.stringify(source)}).then(() => null,
          (e) => ({ name: e.name, message: e.message, line: e.line, inShader: e.inShader }))`);
      const declaration = await problem(flat('0.0, 0.0, 0.0').replace('unlit', 'sideways'));
      assert.equal(declaration.name, 'MaterialError');
      assert.equal(declaration.inShader, false);
      assert.equal(declaration.line, 1);
      const shader = await problem(flat('undeclared'));
      assert.equal(shader.inShader, true);
      assert.equal(shader.line, 3);
      assert.match(shader.message, /undeclared/);
    });
  }

  await check('offers no augmented reality on a desktop', async () => {
    await page.evaluate(`${viewer}.toggleAttribute('ar', true)`);
    assert.equal(await page.evaluate(`${viewer}.canActivateAR`), false);
    assert.equal(await page.evaluate(`${viewer}.activateAR()`), false);
  });

  await check('hands the model to the phone\'s viewer', async () => {
    // What the engine asks of the page, answered as each phone does.
    await page.evaluate(`(() => {
      window.links = [];
      HTMLAnchorElement.prototype.click = function () {
        links.push({ href: this.href, rel: this.rel, child: this.firstChild?.localName });
      };
      window.supports = DOMTokenList.prototype.supports;
      window.agent = Object.getOwnPropertyDescriptor(Navigator.prototype, 'userAgent');
      Object.defineProperty(Navigator.prototype, 'userAgent', {
        configurable: true, get: () => 'Mozilla/5.0 (Linux; Android 16)',
      });
    })()`);
    // The model itself is not at an https address.
    assert.equal(await page.evaluate(`${viewer}.canActivateAR`), false);
    await page.evaluate(`${viewer}.setAttribute('ar-glb', 'https://example.com/m.glb')`);
    assert.equal(await page.evaluate(`${viewer}.canActivateAR`), true);
    assert.equal(await page.evaluate(
      `getComputedStyle(${viewer}.shadowRoot.querySelector('#ar')).display`), 'block');
    assert.equal(await page.evaluate(`${viewer}.activateAR()`), true);
    const [android] = await page.evaluate('links');
    assert.match(android.href, /^intent:\/\/arvr\.google\.com\/scene-viewer\/.*file=https%3A%2F%2Fexample\.com%2Fm\.glb/);

    await page.evaluate(`(() => {
      links.length = 0;
      Object.defineProperty(Navigator.prototype, 'userAgent', agent);
      DOMTokenList.prototype.supports = (token) => token === 'ar';
    })()`);
    assert.equal(await page.evaluate(`${viewer}.activateAR()`), true);
    const [ios] = await page.evaluate('links');
    assert.match(ios.href, /^blob:/);
    assert.equal(ios.rel, 'ar');
    assert.equal(ios.child, 'img');
    await page.evaluate('DOMTokenList.prototype.supports = supports');
  });

  await check('a missing model sends an error', async () => {
    await page.evaluate(`seen.error.length = 0; ${viewer}.src = 'missing.glb'`);
    const message = await page.until('seen.error[0]?.message', 'the error event');
    assert.match(message, /missing\.glb/);
  });

  await check('a removed element lets go, and one put back loads again', async () => {
    await page.evaluate(`(() => {
      window.kept = ${viewer};
      kept.src = 'model.glb';
      kept.remove();
    })()`);
    await page.wait(300);
    await page.evaluate(`seen.load.length = 0; document.body.prepend(kept)`);
    await page.until('seen.load.length', 'a second load');
    await shot('again');
  });

  await check('nothing was thrown', () => assert.deepEqual(page.errors, []));
  await check('only one engine is fetched', () => {
    const other = options.backend === 'webgl2' ? 'engine_webgpu' : 'engine_webgl2';
    assert.ok(!server.requests.some((path) => path.includes(other)));
  });
} catch (error) {
  failed++;
  console.log(`FAIL  ${error.stack ?? error}`);
  console.log(await page.evaluate('JSON.stringify(seen)').catch(() => 'no page'));
  await shot('failed');
} finally {
  await page.close();
  server.close();
  rmSync(site, { recursive: true, force: true });
}
console.log(failed ? `${failed} failed` : 'All passed.');
process.exit(failed ? 1 : 0);
