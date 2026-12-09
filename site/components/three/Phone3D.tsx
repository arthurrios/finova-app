'use client';
import { Suspense, useEffect, useMemo, useRef, type ReactNode } from 'react';
import { Canvas, useFrame, useThree } from '@react-three/fiber';
import { Environment, Lightformer, useGLTF, useTexture, ContactShadows } from '@react-three/drei';
import * as THREE from 'three';
import type { MotionValue } from 'motion/react';
import type { LiveDraw } from './liveDashboard';

useGLTF.preload('/models/phone.glb');

export type PhonePose = {
  /** 0..1 progress the scene reads every frame (scroll). */
  progress?: MotionValue<number>;
  /** Maps progress to rotation/position. Return values are targets; the phone eases toward them. */
  pose?: (p: number) => { rx: number; ry: number; rz?: number; x: number; y: number; z?: number; s?: number };
  /** Index into `screens`; a change spins the phone a half turn and swaps the screen at the back. */
  screen: number;
  screens: string[];
  tilt?: boolean;
  idle?: boolean;
  /** Screens drawn live every frame over their screenshot (index → drawer), so the app moves inside the phone. */
  live?: Record<number, LiveDraw>;
};

const ease = (a: number, b: number, k: number) => a + (b - a) * k;

function PhoneModel({ progress, pose, screen, screens, tilt = true, idle = true, live }: PhonePose) {
  const { scene } = useGLTF('/models/phone.glb');
  const model = useMemo(() => scene.clone(true), [scene]);
  const textures = useTexture(screens);
  const group = useRef<THREE.Group>(null);
  const spin = useRef({ shown: screen, target: screen, angle: 0 });
  const { camera, gl } = useThree();
  const reduce = typeof window !== 'undefined' && matchMedia('(prefers-reduced-motion: reduce)').matches;
  // Mouse in page pixels (null when it leaves the window or on touch).
  const mouse = useRef<{ x: number; y: number } | null>(null);
  // A finger on the screen (only while it is down), for live screens; it does not tilt the phone.
  const touch = useRef<{ x: number; y: number } | null>(null);
  useEffect(() => {
    const move = (e: PointerEvent) => {
      if (e.pointerType === 'touch') { mouse.current = null; if (touch.current) touch.current = { x: e.clientX, y: e.clientY }; }
      else mouse.current = { x: e.clientX, y: e.clientY };
    };
    const down = (e: PointerEvent) => { if (e.pointerType === 'touch') touch.current = { x: e.clientX, y: e.clientY }; };
    const up = (e: PointerEvent) => { if (e.pointerType === 'touch') touch.current = null; };
    const out = (e: MouseEvent) => { if (!e.relatedTarget) mouse.current = null; };
    window.addEventListener('pointermove', move, { passive: true });
    window.addEventListener('pointerdown', down, { passive: true });
    window.addEventListener('pointerup', up, { passive: true });
    window.addEventListener('pointercancel', up, { passive: true });
    document.addEventListener('mouseout', out);
    return () => {
      window.removeEventListener('pointermove', move); window.removeEventListener('pointerdown', down);
      window.removeEventListener('pointerup', up); window.removeEventListener('pointercancel', up);
      document.removeEventListener('mouseout', out);
    };
  }, []);
  // Half the phone's size at scale 1, to know where its edges are on screen.
  const half = useMemo(() => { const s = new THREE.Box3().setFromObject(model).getSize(new THREE.Vector3()); return { w: s.x / 2, h: s.y / 2 }; }, [model]);
  const tmp = useMemo(() => new THREE.Vector3(), []);

  const screenMat = useMemo(() => new THREE.MeshBasicMaterial({ toneMapped: false }), []);
  // A canvas per live screen, the same size as its screenshot; its texture replaces the image.
  const canvases = useMemo(() => {
    const out: Record<number, { ctx: CanvasRenderingContext2D; tex: THREE.CanvasTexture; img: HTMLImageElement; draw: LiveDraw; t0: number }> = {};
    if (!live) return out;
    for (const [k, draw] of Object.entries(live)) {
      const i = Number(k);
      const img = textures[i]?.image as HTMLImageElement | undefined;
      if (!img) continue;
      const c = document.createElement('canvas');
      c.width = img.width; c.height = img.height;
      const tex = new THREE.CanvasTexture(c);
      tex.colorSpace = THREE.SRGBColorSpace; tex.anisotropy = 8;
      out[i] = { ctx: c.getContext('2d')!, tex, img, draw, t0: -1 };
    }
    return out;
  }, [live, textures]);
  const texFor = (i: number) => canvases[i]?.tex ?? textures[i];
  const pointer = useRef<{ x: number; y: number } | null>(null);
  useEffect(() => {
    textures.forEach((t) => { t.colorSpace = THREE.SRGBColorSpace; t.anisotropy = 8; t.flipY = true; t.needsUpdate = true; });
    model.traverse((o) => {
      const m = o as THREE.Mesh;
      if (m.isMesh && m.name === 'Screen') m.material = screenMat;
    });
    screenMat.map = texFor(spin.current.shown);
    screenMat.needsUpdate = true;
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [model, textures, screenMat, canvases]);

  useEffect(() => {
    spin.current.target = screen;
    if (reduce) { spin.current.shown = screen; screenMat.map = texFor(screen); screenMat.needsUpdate = true; }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [screen, reduce, screenMat, textures, canvases]);

  useFrame((state, dt) => {
    const g = group.current; if (!g) return;
    const s = spin.current;
    // Screen change: turn the phone around its long axis; swap the texture while its back faces us.
    if (s.target !== s.shown || s.angle > 0) {
      s.angle = Math.min(Math.PI * 2, s.angle + dt * 7);
      if (s.angle >= Math.PI && s.target !== s.shown) { s.shown = s.target; screenMat.map = texFor(s.shown); screenMat.needsUpdate = true; }
      if (s.angle >= Math.PI * 2) s.angle = 0;
    }
    const p = progress?.get() ?? 0;
    const t = pose ? pose(p) : { rx: 0, ry: 0, x: 0, y: 0 };
    const k = 1 - Math.pow(0.001, dt);
    // Tilt toward the mouse. Zero at the phone's centre, strongest a little past its edges,
    // then it fades as the mouse moves away, so the phone only reacts when the mouse is near it.
    let tx = 0, ty = 0;
    const m = mouse.current;
    pointer.current = null;
    const at = touch.current ?? m;
    if (at && canvases[s.shown]) {
      // The mouse over the phone, as 0..1 across and down its face (for live screens).
      const rect = gl.domElement.getBoundingClientRect();
      tmp.setFromMatrixPosition(g.matrixWorld).project(camera);
      const cx = rect.left + ((tmp.x + 1) / 2) * rect.width;
      const cy = rect.top + ((1 - tmp.y) / 2) * rect.height;
      const cam = camera as THREE.PerspectiveCamera;
      const dist = cam.position.distanceTo(g.getWorldPosition(new THREE.Vector3()));
      const ppu = rect.height / (2 * Math.tan(THREE.MathUtils.degToRad(cam.fov) / 2) * dist);
      const u = (at.x - cx) / (half.w * g.scale.x * ppu), v = (at.y - cy) / (half.h * g.scale.y * ppu);
      if (Math.abs(u) < 1 && Math.abs(v) < 1) pointer.current = { x: (u + 1) / 2, y: (v + 1) / 2 };
    }
    const lv = canvases[s.shown];
    if (lv) {
      if (lv.t0 < 0) lv.t0 = state.clock.elapsedTime;
      lv.draw(lv.ctx, lv.img, state.clock.elapsedTime - lv.t0, pointer.current);
      lv.tex.needsUpdate = true;
    }
    for (const [k, c] of Object.entries(canvases)) if (Number(k) !== s.shown) c.t0 = -1;
    if (tilt && !reduce && m) {
      const rect = gl.domElement.getBoundingClientRect();
      tmp.setFromMatrixPosition(g.matrixWorld).project(camera);
      const cx = rect.left + ((tmp.x + 1) / 2) * rect.width;
      const cy = rect.top + ((1 - tmp.y) / 2) * rect.height;
      const cam = camera as THREE.PerspectiveCamera;
      const dist = cam.position.distanceTo(g.getWorldPosition(new THREE.Vector3()));
      const pxPerUnit = rect.height / (2 * Math.tan(THREE.MathUtils.degToRad(cam.fov) / 2) * dist);
      const dx = (m.x - cx) / (half.w * g.scale.x * pxPerUnit);
      const dy = (m.y - cy) / (half.h * g.scale.y * pxPerUnit);
      const r = Math.hypot(dx, dy);
      if (r > 1e-3) {
        const edge = 1.25;
        const s = r <= edge ? r / edge : Math.exp(-(r - edge) * 0.9);
        ty = (dx / r) * s * 0.34;
        tx = (dy / r) * s * 0.2;
      }
    }
    const bob = idle && !reduce ? Math.sin(state.clock.elapsedTime * 0.8) * 0.03 : 0;
    g.rotation.x = ease(g.rotation.x, t.rx + tx, k);
    g.rotation.y = ease(g.rotation.y, t.ry + ty, k) ;
    g.rotation.z = ease(g.rotation.z, t.rz ?? 0, k);
    g.position.x = ease(g.position.x, t.x, k);
    g.position.y = ease(g.position.y, t.y + bob, k);
    g.position.z = ease(g.position.z, t.z ?? 0, k);
    const sc = ease(g.scale.x, t.s ?? 1, k); g.scale.setScalar(sc);
    g.children[0].rotation.y = s.angle; // the spin lives on the inner model so it adds to the pose
  });

  return (
    <group ref={group}>
      <primitive object={model} />
    </group>
  );
}

/** Studio light made of soft panels, so no HDR file has to be downloaded. */
export function Studio({ tint = '#DA4BDD' }: { tint?: string }) {
  return (
    <>
      <ambientLight intensity={0.5} />
      <directionalLight position={[3, 4, 5]} intensity={1.4} />
      <Environment resolution={256} frames={1}>
        <Lightformer form="rect" intensity={3} position={[0, 3, 4]} scale={[6, 1.2, 1]} />
        <Lightformer form="rect" intensity={2} color={tint} position={[-4, 0, 2]} rotation-y={Math.PI / 2} scale={[4, 3, 1]} />
        <Lightformer form="rect" intensity={1.4} position={[4, -1, 2]} rotation-y={-Math.PI / 2} scale={[4, 2, 1]} />
        <Lightformer form="ring" intensity={1.2} color={tint} position={[0, 0, -4]} scale={3} />
      </Environment>
    </>
  );
}

export function PhoneCanvas({ children, shadow = false, tint, className, fov = 22, logo, ...phone }: PhonePose & { children?: ReactNode; shadow?: boolean; tint?: string; className?: string; fov?: number; logo?: { position: [number, number, number]; scale: number } }) {
  return (
    <Canvas className={className} dpr={[1, 1.75]} camera={{ position: [0, 0, 5], fov }} gl={{ antialias: true, alpha: true }} style={{ pointerEvents: 'none' }} eventSource={typeof document !== 'undefined' ? document.body : undefined} eventPrefix="client">
      <Suspense fallback={null}>
        <Studio tint={tint} />
        <PhoneModel {...phone} />
        {logo && <LogoMark progress={phone.progress} position={logo.position} scale={logo.scale} />}
        {shadow && <ContactShadows position={[0, -1.05, 0]} opacity={0.35} scale={4} blur={2.6} far={2} />}
        {children}
      </Suspense>
    </Canvas>
  );
}

useGLTF.preload('/models/logo.glb');

/** The app mark as two glossy slabs. It turns slowly with scroll; the cards drift apart a little. */
export function LogoMark({ progress, position = [0, 0, -1.5], scale = 1.4, spread = 0.35 }: { progress?: MotionValue<number>; position?: [number, number, number]; scale?: number; spread?: number }) {
  const { scene } = useGLTF('/models/logo.glb');
  const model = useMemo(() => scene.clone(true), [scene]);
  const ref = useRef<THREE.Group>(null);
  const parts = useRef<{ back?: THREE.Object3D; front?: THREE.Object3D }>({});
  useEffect(() => {
    model.traverse((o) => {
      const m = o as THREE.Mesh;
      if (!m.isMesh) return;
      const front = m.name.startsWith('Front');
      m.material = new THREE.MeshPhysicalMaterial({ color: front ? '#DA4BDD' : '#7A2F7C', roughness: front ? 0.22 : 0.35, metalness: 0.05, clearcoat: 1, clearcoatRoughness: 0.15, sheen: 0.6, sheenColor: new THREE.Color('#F08BF2') });
      if (front) parts.current.front = m; else parts.current.back = m;
    });
  }, [model]);
  const reduce = typeof window !== 'undefined' && matchMedia('(prefers-reduced-motion: reduce)').matches;
  useFrame((state, dt) => {
    const g = ref.current; if (!g) return;
    const p = progress?.get() ?? 0;
    const t = reduce ? 0 : state.clock.elapsedTime;
    const k = 1 - Math.pow(0.002, dt);
    g.rotation.y = ease(g.rotation.y, -0.5 + p * 1.2 + Math.sin(t * 0.3) * 0.12, k);
    g.rotation.x = ease(g.rotation.x, 0.25 - p * 0.4, k);
    g.rotation.z = ease(g.rotation.z, Math.sin(t * 0.2) * 0.05, k);
    const s = spread * (0.4 + p);
    if (parts.current.front) parts.current.front.position.z = ease(parts.current.front.position.z, s, k);
    if (parts.current.back) parts.current.back.position.z = ease(parts.current.back.position.z, -s, k);
  });
  return (
    <group ref={ref} position={position} scale={scale}>
      <primitive object={model} />
    </group>
  );
}
