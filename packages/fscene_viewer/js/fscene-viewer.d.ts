/** The engine version this package was built from. */
export declare const version: string;

/** Three numbers, x, y and z. */
export type Vector3Tuple = [x: number, y: number, z: number];

/** A camera that orbits a point. Angles are in degrees. */
export interface ViewerCamera {
  /** The angle around the vertical axis. 0 looks at the model's front. */
  azimuth: number;
  /** The angle above the target. 0 is level with it. */
  elevation: number;
  /** The distance from the target, in the model's units (meters in glTF). */
  distance: number;
  /** The point the camera orbits. */
  target: Vector3Tuple;
  /** The vertical field of view. */
  fieldOfView: number;
}

/** A point on the model, in the space a hotspot's attributes are written in. */
export interface ModelPoint {
  position: Vector3Tuple;
  normal: Vector3Tuple;
  /** The name of the node that was hit. */
  node: string;
}

/** What the model offers, known once it has loaded. */
export interface LoadDetail {
  variants: string[];
  animations: string[];
}

/** Why a material's source does not compile. */
export interface MaterialError extends Error {
  name: 'MaterialError';
  /** The line of the source, when the problem has one. */
  line: number | null;
  /** Whether its GLSL is what failed, and not the declaration around it. */
  inShader: boolean;
}

export interface ProgressDetail {
  /** From 0 to 1, or null while the size of the download is unknown. */
  fraction: number | null;
}

export interface ErrorDetail {
  message: string;
}

export interface FsceneViewerEventMap {
  /** The model is on the canvas. */
  'load': CustomEvent<LoadDetail>;
  /** The model is downloading. */
  'progress': CustomEvent<ProgressDetail>;
  /** The camera moved, from input, from code, or while it settles. */
  'camera-change': CustomEvent<ViewerCamera>;
  /** The engine, the model or the environment failed to load. */
  'error': CustomEvent<ErrorDetail>;
}

/** The `<fscene-viewer>` element. See the README for its attributes. */
export declare class FsceneViewerElement extends HTMLElement {
  /**
   * The directory the engine and its shaders are served from, this module's
   * own by default. Set it before the first viewer starts when a bundler
   * moved this module away from them.
   */
  static assetBase: string;

  /** The address of the `.glb` or `.gltf` shown. */
  src: string;
  /** The address of an image that lights the model. Empty for the studio. */
  environment: string;
  /** The address of an image shown until the model is. */
  poster: string;
  /** Describes the model to assistive technology. */
  alt: string;
  exposure: number;
  /** Whether the camera turns around the model while the user is idle. */
  autoRotate: boolean;
  /** Whether the model's animation plays once it has loaded. */
  autoplay: boolean;
  /** Whether the model casts a soft shadow on an unseen ground. */
  groundShadow: boolean;
  /** The material variant shown, or null for the model's own materials. */
  variant: string | null;

  /** Whether the model is on the canvas. */
  readonly loaded: boolean;
  /** The names of the model's material variants. */
  readonly variants: string[];
  /** The names of the model's animations. */
  readonly animations: string[];
  /** The names of the model's own materials. */
  readonly materials: string[];
  /** The animation that is playing, or null. */
  readonly playing: string | null;

  /**
   * The camera as it is now. Before the model has loaded it holds only what
   * the attributes say. Setting it is `jumpTo`.
   */
  get camera(): ViewerCamera | Partial<ViewerCamera>;
  set camera(value: Partial<ViewerCamera>);

  /** Moves the camera at once. What is left out is the framed default. */
  jumpTo(camera: Partial<ViewerCamera>): void;
  /**
   * Eases the camera over `duration` milliseconds, or its usual settling
   * time. It jumps for a user who asked for less motion.
   */
  animateTo(camera: Partial<ViewerCamera>, options?: { duration?: number }): void;
  /** Fits the whole model again, keeping the angles. */
  reframe(): void;

  /**
   * Plays an animation from its start, the model's first when unnamed.
   * Returns whether there is one.
   */
  play(name?: string | null, options?: { loop?: boolean }): boolean;
  /** Stops the animation, leaving the model in its pose. */
  stop(): void;

  /**
   * Draws the model with a `.fmat` material compiled in the page, in place of
   * its material `name` or of all of them. Null puts the model's own back.
   * Rejects with a `MaterialError` when the source does not compile, and the
   * model keeps what it had.
   *
   * The first call fetches the shader compilers, one to two megabytes.
   */
  setMaterial(source: string | null, options?: { name?: string }): Promise<void>;

  /**
   * The point of the model under a pointer event's `clientX` and `clientY`,
   * or null over the background. Its values are what a hotspot takes.
   */
  pick(clientX: number, clientY: number): ModelPoint | null;
  /** The canvas as an image, the model over transparency. */
  capture(options?: { type?: string; quality?: number }): Promise<Blob>;
  /** The model as it stands, its variant and pose included, as a file. */
  exportModel(format?: 'glb' | 'usdz'): Promise<Blob>;

  /** Whether the device can show the model in augmented reality. */
  readonly canActivateAR: boolean;
  /**
   * Opens the model in the device's augmented reality viewer. Call it from a
   * tap. Resolves to whether one opened.
   */
  activateAR(): Promise<boolean>;

  addEventListener<K extends keyof FsceneViewerEventMap>(
    type: K,
    listener: (this: FsceneViewerElement, event: FsceneViewerEventMap[K]) => void,
    options?: boolean | AddEventListenerOptions,
  ): void;
  addEventListener(
    type: string,
    listener: EventListenerOrEventListenerObject,
    options?: boolean | AddEventListenerOptions,
  ): void;
  removeEventListener<K extends keyof FsceneViewerEventMap>(
    type: K,
    listener: (this: FsceneViewerElement, event: FsceneViewerEventMap[K]) => void,
    options?: boolean | EventListenerOptions,
  ): void;
  removeEventListener(
    type: string,
    listener: EventListenerOrEventListenerObject,
    options?: boolean | EventListenerOptions,
  ): void;
}

declare global {
  interface HTMLElementTagNameMap {
    'fscene-viewer': FsceneViewerElement;
  }
}
