// <fscene-viewer>, a custom element that shows one 3D model.
//
// This module is the element: its attributes, slots, events and JavaScript
// API. The engine that draws is a script of its own, which the first viewer
// near the screen adds to the page. See README.md, and fscene-viewer.d.ts for
// the types.

/** The engine version this package was built from. */
export const version = '__VERSION__';

// What a first frame is sure to fetch, by backend, filled in by the build.
const preloads = /* __PRELOADS__ */ {};

const template = document.createElement('template');
template.innerHTML = `
<style>
  :host { display: block; position: relative; width: 300px; height: 300px; overflow: hidden; contain: strict; }
  :host([hidden]) { display: none; }
  canvas { display: block; position: absolute; inset: 0; width: 100%; height: 100%; cursor: grab; }
  canvas:active { cursor: grabbing; }
  canvas:focus-visible { outline: 2px solid Highlight; outline-offset: -2px; }
  :host([controls="none"]) canvas { cursor: auto; pointer-events: none; }
  #poster { position: absolute; inset: 0; pointer-events: none; transition: opacity 0.3s; }
  #poster img { width: 100%; height: 100%; object-fit: contain; }
  #poster.done { opacity: 0; visibility: hidden; transition: opacity 0.3s, visibility 0s 0.3s; }
  #hotspots { position: absolute; inset: 0; pointer-events: none; }
  .hotspot { position: absolute; left: 0; top: 0; visibility: hidden; pointer-events: auto; }
  #ar { position: absolute; right: 16px; bottom: 16px; }
  #ar[hidden] { display: none; }
  #ar button { font: 500 14px/1 system-ui, sans-serif; padding: 12px 16px; border: 0; border-radius: 999px; background: #fff; color: #1f2328; box-shadow: 0 1px 4px rgb(0 0 0 / 0.3); cursor: pointer; }
</style>
<canvas part="canvas" role="img"></canvas>
<div id="poster" part="poster"><slot name="poster"></slot></div>
<div id="hotspots"></div>
<div id="ar" hidden><slot name="ar-button"><button type="button" part="ar-button">View in your space</button></slot></div>
<slot></slot>`;

// One engine for each backend a page's viewers ask for.
const engines = new Map();

function startEngine(backend, base) {
  const assets = new URL('assets/', base).href;
  for (const path of preloads[backend] ?? []) preload(new URL(path, base).href);
  return new Promise((resolve, reject) => {
    const hosts = (globalThis.__fsceneViewer ??= {});
    hosts[backend] = {
      assets,
      ready: resolve,
      failed: (message) => reject(new Error(message)),
    };
    const script = document.createElement('script');
    script.src = new URL(`engine_${backend}.js`, base).href;
    script.onerror = () => reject(new Error(`Could not load ${script.src}`));
    document.head.append(script);
  });
}

function preload(href) {
  const link = document.createElement('link');
  link.rel = 'preload';
  link.as = 'fetch';
  link.crossOrigin = 'anonymous';
  link.href = href;
  document.head.append(link);
}

let autoBackend;
async function pickBackend(wanted) {
  if (wanted === 'webgpu') return 'webgpu';
  if (wanted !== 'auto') return 'webgl2';
  autoBackend ??= Promise.resolve(navigator.gpu?.requestAdapter())
    .then((adapter) => (adapter ? 'webgpu' : 'webgl2'), () => 'webgl2');
  return autoBackend;
}

// '45deg', '0.8rad' or a plain number of degrees, as degrees.
function parseAngle(text) {
  const value = Number.parseFloat(text);
  if (!Number.isFinite(value)) return undefined;
  return /rad$/.test(text) ? (value * 180) / Math.PI : value;
}

function parseVector(text) {
  const parts = (text ?? '').trim().split(/[\s,]+/).map(Number.parseFloat);
  return parts.length === 3 && parts.every(Number.isFinite) ? parts : undefined;
}

// '<azimuth> <elevation> [<distance>|auto]', all optional from the end.
function parseCamera(text, target, fieldOfView) {
  const [azimuth, elevation, distance] = (text ?? '').trim().split(/\s+/);
  const camera = {};
  const put = (name, value) => {
    if (value !== undefined && !Number.isNaN(value)) camera[name] = value;
  };
  put('azimuth', parseAngle(azimuth));
  put('elevation', parseAngle(elevation));
  put('distance', distance === undefined ? undefined : Number.parseFloat(distance));
  put('target', parseVector(target));
  put('fieldOfView', fieldOfView == null ? undefined : parseAngle(fieldOfView));
  return camera;
}

function numberOf(text, otherwise) {
  const value = Number.parseFloat(text ?? '');
  return Number.isFinite(value) ? value : otherwise;
}

/** The `<fscene-viewer>` element. */
export class FsceneViewerElement extends HTMLElement {
  /**
   * The directory the engine and its shaders are served from, this module's
   * own by default. Set it before the first viewer starts when a bundler
   * moved this module away from them.
   */
  static assetBase = new URL('./', import.meta.url).href;

  static observedAttributes = [
    'src', 'environment', 'exposure', 'tone-mapping', 'ground-shadow',
    'camera', 'camera-target', 'field-of-view', 'controls', 'wheel-zoom',
    'auto-rotate', 'auto-rotate-delay', 'auto-rotate-speed', 'poster', 'alt',
    'variant', 'animation', 'autoplay', 'ar', 'ar-glb', 'ar-usdz',
  ];

  #canvas;
  #poster;
  #hotspotLayer;
  #ar;
  #handle = null;
  #starting = null;
  #near = false;
  #loaded = false;
  #cameraQueued = false;
  // The load in flight, so a later one's events are told from it.
  #load = 0;
  #observer = null;
  #children = new MutationObserver(() => this.#syncHotspots());
  /** @type {Map<Element, {box: HTMLElement, point: object}>} */
  #hotspots = new Map();

  constructor() {
    super();
    const root = this.attachShadow({ mode: 'open' });
    root.append(template.content.cloneNode(true));
    this.#canvas = root.querySelector('canvas');
    this.#poster = root.querySelector('#poster');
    this.#hotspotLayer = root.querySelector('#hotspots');
    this.#ar = root.querySelector('#ar');
    this.#ar.addEventListener('click', () => this.activateAR().catch((error) => this.#fail(error)));
    // A hotspot with a camera flies there.
    this.#hotspotLayer.addEventListener('click', (event) => {
      const child = event.target.closest?.('[slot^="hotspot"]');
      if (child?.dataset.camera) {
        this.animateTo(parseCamera(
          child.dataset.camera, child.dataset.cameraTarget, child.dataset.fieldOfView));
      }
    });
  }

  connectedCallback() {
    this.#syncLabel();
    this.#syncPoster();
    this.#children.observe(this, {
      childList: true,
      subtree: true,
      attributes: true,
      attributeFilter: ['slot', 'data-position', 'data-normal', 'data-node'],
    });
    this.#syncHotspots();
    this.#observer = new IntersectionObserver((entries) => {
      if (!entries.at(-1).isIntersecting) return;
      this.#observer.disconnect();
      this.#near = true;
      this.#start();
    }, { rootMargin: '400px' });
    if (this.getAttribute('loading') === 'eager') {
      this.#near = true;
      this.#start();
    } else {
      this.#observer.observe(this);
    }
  }

  disconnectedCallback() {
    this.#observer?.disconnect();
    this.#children.disconnect();
    // A move within the page disconnects and connects again at once.
    queueMicrotask(() => {
      if (this.isConnected) return;
      this.#load++;
      this.#handle?.dispose();
      this.#handle = null;
      this.#starting = null;
      this.#near = false;
      this.#loaded = false;
      this.#poster.classList.remove('done');
      // A disposed canvas cannot be given to another viewer.
      const canvas = this.#canvas.cloneNode(false);
      this.#canvas.replaceWith(canvas);
      this.#canvas = canvas;
    });
  }

  attributeChangedCallback(name, before, after) {
    if (before === after) return;
    if (name === 'alt') return this.#syncLabel();
    if (name === 'poster') return this.#syncPoster();
    if (name === 'src' && this.#near && !this.#handle) this.#start();
    if (this.#handle) this.#apply(name);
  }

  // ----- starting and loading -----

  #start() {
    if (this.#starting || !this.#near || !this.src) return;
    const starting = this.#starting = (async () => {
      const source = this.#resolve(this.src);
      const backend = await pickBackend(this.getAttribute('backend'));
      // The model downloads beside the engine and not after it.
      preload(source);
      const base = FsceneViewerElement.assetBase;
      if (!engines.has(backend)) engines.set(backend, startEngine(backend, base));
      const createViewer = await engines.get(backend);
      if (this.#starting !== starting) return;
      this.#handle = createViewer(this.#canvas, {
        cameraChanged: () => this.#queueCameraEvent(),
        frameShown: () => this.#placeHotspots(),
      });
      for (const name of FsceneViewerElement.observedAttributes) {
        if (name !== 'src') this.#apply(name, true);
      }
      this.#apply('src');
    })().catch((error) => this.#fail(error));
  }

  #resolve(url) {
    return new URL(url, this.ownerDocument.baseURI).href;
  }

  #fail(error) {
    const message = error instanceof Error ? error.message : String(error);
    this.#emit('error', { message });
  }

  #emit(type, detail) {
    this.dispatchEvent(new CustomEvent(type, { detail }));
  }

  // Hands the attribute [name] to the engine. While [starting], one that is
  // absent is left at the engine's default.
  #apply(name, starting = false) {
    const handle = this.#handle;
    const value = this.getAttribute(name);
    if (starting && value === null && name !== 'camera' && name !== 'controls') return;
    switch (name) {
      case 'src':
        this.#loadModel(value);
        break;
      case 'environment':
        handle.setEnvironment(value ? this.#resolve(value) : null)
          .catch((error) => this.#fail(error));
        break;
      case 'exposure':
        handle.setExposure(numberOf(value, 1));
        break;
      case 'tone-mapping':
        handle.setToneMapping(value);
        break;
      case 'ground-shadow':
        handle.setGroundShadow(value !== null);
        break;
      case 'camera':
      case 'camera-target':
      case 'field-of-view': {
        const camera = this.#attributeCamera();
        handle.setInitialCamera(camera);
        if (this.#loaded) handle.animateTo(camera, null);
        break;
      }
      case 'controls':
      case 'wheel-zoom': {
        const on = (this.getAttribute('controls') ?? 'orbit zoom keyboard').split(/\s+/);
        handle.setInput(
          on.includes('orbit'), on.includes('zoom'), on.includes('pan'),
          on.includes('keyboard'), this.getAttribute('wheel-zoom') ?? 'modifier');
        break;
      }
      case 'auto-rotate':
      case 'auto-rotate-delay':
      case 'auto-rotate-speed':
        handle.setAutoRotate(
          this.hasAttribute('auto-rotate'),
          numberOf(this.getAttribute('auto-rotate-speed'), 30),
          numberOf(this.getAttribute('auto-rotate-delay'), 3000));
        break;
      case 'variant':
        handle.setVariant(value);
        break;
      case 'animation':
      case 'autoplay':
        if (this.#loaded) this.#applyAutoplay();
        break;
      case 'ar':
      case 'ar-glb':
      case 'ar-usdz':
        this.#syncAR();
        break;
    }
  }

  #attributeCamera() {
    return parseCamera(
      this.getAttribute('camera'), this.getAttribute('camera-target'),
      this.getAttribute('field-of-view'));
  }

  #applyAutoplay() {
    if (this.autoplay) this.#handle.play(this.getAttribute('animation'), true);
    else this.#handle.stop();
  }

  async #loadModel(src) {
    const load = ++this.#load;
    if (!src) return;
    this.#loaded = false;
    try {
      const shown = await this.#handle.load(this.#resolve(src), (fraction) => {
        if (load === this.#load) this.#emit('progress', { fraction: fraction ?? null });
      });
      if (!shown || load !== this.#load) return;
    } catch (error) {
      if (load === this.#load) this.#fail(error);
      return;
    }
    this.#loaded = true;
    if (this.autoplay) this.#applyAutoplay();
    this.#poster.classList.add('done');
    this.#syncAR();
    this.#placeHotspots();
    this.#emit('load', { variants: this.variants, animations: this.animations });
  }

  // ----- what is laid over the canvas -----

  #syncLabel() {
    this.#canvas.setAttribute('aria-label', this.getAttribute('alt') ?? '3D model');
  }

  #syncPoster() {
    const url = this.getAttribute('poster');
    const slot = this.#poster.querySelector('slot');
    slot.replaceChildren();
    if (!url) return;
    const image = document.createElement('img');
    image.src = url;
    image.alt = '';
    slot.append(image);
  }

  #syncHotspots() {
    const kept = new Map();
    for (const child of this.children) {
      const name = child.getAttribute('slot') ?? '';
      if (!name.startsWith('hotspot')) continue;
      const position = parseVector(child.dataset.position);
      if (!position) continue;
      let hotspot = this.#hotspots.get(child);
      if (!hotspot) {
        const box = document.createElement('div');
        box.className = 'hotspot';
        box.append(document.createElement('slot'));
        this.#hotspotLayer.append(box);
        hotspot = { box, point: null };
      }
      // Two children cannot share a slot and sit in two places.
      const taken = [...kept.keys()].some((other) => other.slot === name);
      if (name === 'hotspot' || taken) child.slot = `hotspot-${nextHotspot++}`;
      hotspot.box.firstChild.name = child.slot;
      hotspot.point = { position };
      const normal = parseVector(child.dataset.normal);
      if (normal) hotspot.point.normal = normal;
      if (child.dataset.node) hotspot.point.node = child.dataset.node;
      kept.set(child, hotspot);
    }
    for (const [child, { box }] of this.#hotspots) {
      if (!kept.has(child)) box.remove();
    }
    this.#hotspots = kept;
    this.#placeHotspots();
  }

  #placeHotspots() {
    for (const { box, point } of this.#hotspots.values()) {
      const at = this.#loaded ? this.#handle?.place(point) : null;
      box.style.visibility = at ? 'visible' : 'hidden';
      if (!at) continue;
      box.style.opacity = at.opacity;
      box.style.transform = `translate(-50%, -50%) translate(${at.x}px, ${at.y}px)`;
    }
  }

  // At most one event for each frame, however often the camera changes in it.
  #queueCameraEvent() {
    if (this.#cameraQueued || !this.#loaded) return;
    this.#cameraQueued = true;
    requestAnimationFrame(() => {
      this.#cameraQueued = false;
      if (this.#loaded) this.#emit('camera-change', this.camera);
    });
  }

  // ----- properties -----

  get src() { return this.getAttribute('src') ?? ''; }
  set src(value) { this.#reflect('src', value); }

  get environment() { return this.getAttribute('environment') ?? ''; }
  set environment(value) { this.#reflect('environment', value); }

  get poster() { return this.getAttribute('poster') ?? ''; }
  set poster(value) { this.#reflect('poster', value); }

  get alt() { return this.getAttribute('alt') ?? ''; }
  set alt(value) { this.#reflect('alt', value); }

  get autoRotate() { return this.hasAttribute('auto-rotate'); }
  set autoRotate(value) { this.toggleAttribute('auto-rotate', Boolean(value)); }

  get autoplay() { return this.hasAttribute('autoplay'); }
  set autoplay(value) { this.toggleAttribute('autoplay', Boolean(value)); }

  get groundShadow() { return this.hasAttribute('ground-shadow'); }
  set groundShadow(value) { this.toggleAttribute('ground-shadow', Boolean(value)); }

  get exposure() { return numberOf(this.getAttribute('exposure'), 1); }
  set exposure(value) { this.#reflect('exposure', value); }

  get variant() { return this.getAttribute('variant'); }
  set variant(value) { this.#reflect('variant', value); }

  /** Whether the model is on the canvas. */
  get loaded() { return this.#loaded; }

  get variants() { return this.#loaded ? this.#handle.getVariants() : []; }
  get animations() { return this.#loaded ? this.#handle.getAnimations() : []; }
  get materials() { return this.#loaded ? this.#handle.getMaterials() : []; }
  get playing() { return this.#loaded ? this.#handle.getPlaying() ?? null : null; }

  get camera() {
    return this.#loaded ? this.#handle.getCamera() : this.#attributeCamera();
  }
  set camera(value) { this.jumpTo(value); }

  #reflect(name, value) {
    if (value === null || value === undefined || value === '') this.removeAttribute(name);
    else this.setAttribute(name, String(value));
  }

  // ----- methods -----

  jumpTo(camera) { if (this.#loaded) this.#handle.jumpTo(camera); }

  animateTo(camera, options = {}) {
    if (this.#loaded) this.#handle.animateTo(camera, options.duration ?? null);
  }

  reframe() { if (this.#loaded) this.#handle.reframe(); }

  play(name, options = {}) {
    return this.#loaded && this.#handle.play(name ?? null, options.loop ?? true);
  }

  stop() { if (this.#loaded) this.#handle.stop(); }

  async setMaterial(source, options = {}) {
    this.#checkLoaded('setMaterial');
    const tools = new URL('shader_tools/', FsceneViewerElement.assetBase).href;
    const problem = await this.#handle.setMaterial(source ?? null, options.name ?? null, tools);
    if (!problem) return;
    throw Object.assign(new Error(problem.message), {
      name: 'MaterialError', line: problem.line ?? null, inShader: problem.inShader,
    });
  }

  pick(clientX, clientY) {
    if (!this.#loaded) return null;
    const box = this.#canvas.getBoundingClientRect();
    return this.#handle.pick(clientX - box.left, clientY - box.top) ?? null;
  }

  capture(options = {}) {
    this.#checkLoaded('capture');
    return new Promise((resolve, reject) => {
      this.#handle.afterNextFrame(() => {
        this.#canvas.toBlob(
          (blob) => (blob ? resolve(blob) : reject(new Error('The canvas gave no image.'))),
          options.type ?? 'image/png', options.quality);
      });
    });
  }

  async exportModel(format = 'glb') {
    this.#checkLoaded('exportModel');
    const bytes = await this.#handle.exportModel(format);
    return new Blob([bytes], {
      type: format === 'usdz' ? 'model/vnd.usdz+zip' : 'model/gltf-binary',
    });
  }

  #checkLoaded(what) {
    if (!this.#loaded) throw new Error(`${what}() needs a loaded model. Wait for the load event.`);
  }

  // ----- augmented reality -----

  get canActivateAR() {
    if (!this.#loaded || !this.hasAttribute('ar')) return false;
    const viewer = this.#handle.arViewer();
    if (viewer === 'quickLook') return true;
    return viewer === 'sceneViewer' && this.#arGlb().startsWith('https:');
  }

  #arGlb() {
    return this.#resolve(this.getAttribute('ar-glb') ?? this.src);
  }

  #syncAR() { this.#ar.hidden = !this.canActivateAR; }

  async activateAR() {
    if (!this.canActivateAR) return false;
    let usdz = this.getAttribute('ar-usdz');
    let made = null;
    if (usdz) {
      usdz = this.#resolve(usdz);
    } else if (this.#handle.arViewer() === 'quickLook') {
      usdz = made = URL.createObjectURL(await this.exportModel('usdz'));
    }
    const opened = this.#handle.openAr({
      glb: this.#arGlb(),
      usdz: usdz ?? undefined,
      title: this.alt || undefined,
      resizable: this.getAttribute('ar-scale') !== 'fixed',
      onWalls: this.getAttribute('ar-placement') === 'wall',
    });
    // Long enough for the viewer to have read the file.
    if (made) setTimeout(() => URL.revokeObjectURL(made), 60000);
    return opened;
  }
}

let nextHotspot = 1;

if (!customElements.get('fscene-viewer')) {
  customElements.define('fscene-viewer', FsceneViewerElement);
}
