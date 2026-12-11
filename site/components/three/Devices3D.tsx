'use client';
import { Suspense, useEffect, useMemo, useRef } from 'react';
import { Canvas, useFrame, useThree } from '@react-three/fiber';
import { ContactShadows, RoundedBox, useTexture } from '@react-three/drei';
import * as THREE from 'three';
import type { MotionValue } from 'motion/react';
import { Studio } from './Phone3D';

/** A rounded rectangle with UVs from 0 to 1, so a screenshot fills it edge to edge. */
function screenGeo(w: number, h: number, r: number) {
  const s = new THREE.Shape();
  const x = -w / 2, y = -h / 2;
  s.moveTo(x + r, y); s.lineTo(x + w - r, y); s.quadraticCurveTo(x + w, y, x + w, y + r);
  s.lineTo(x + w, y + h - r); s.quadraticCurveTo(x + w, y + h, x + w - r, y + h);
  s.lineTo(x + r, y + h); s.quadraticCurveTo(x, y + h, x, y + h - r);
  s.lineTo(x, y + r); s.quadraticCurveTo(x, y, x + r, y);
  const g = new THREE.ShapeGeometry(s, 12);
  const pos = g.attributes.position as THREE.BufferAttribute;
  const uv = new Float32Array(pos.count * 2);
  for (let i = 0; i < pos.count; i++) { uv[i * 2] = (pos.getX(i) - x) / w; uv[i * 2 + 1] = (pos.getY(i) - y) / h; }
  g.setAttribute('uv', new THREE.BufferAttribute(uv, 2));
  return g;
}

const btnMat = new THREE.MeshStandardMaterial({ color: '#2a2a2e', metalness: 0.7, roughness: 0.3 });
const body = new THREE.MeshPhysicalMaterial({ color: '#1d1d20', metalness: 0.65, roughness: 0.32, clearcoat: 0.6, clearcoatRoughness: 0.2 });
const ease = (a: number, b: number, k: number) => a + (b - a) * k;

/** A slab device (iPad or iPhone): body and screen; the phone also gets its island and side buttons. */
function Slab({ tex, w, h, d, r, bezel, island, buttons }: { tex: THREE.Texture; w: number; h: number; d: number; r: number; bezel: number; island?: boolean; buttons?: boolean }) {
  const geo = useMemo(() => screenGeo(w - bezel * 2, h - bezel * 2, Math.max(0.01, r - bezel * 0.6)), [w, h, r, bezel]);
  const mat = useMemo(() => new THREE.MeshBasicMaterial({ map: tex, toneMapped: false }), [tex]);
  return (
    <group>
      <RoundedBox args={[w, h, d]} radius={r} smoothness={5} material={body} />
      <mesh geometry={geo} material={mat} position={[0, 0, d / 2 + 0.002]} />
      {island && (
        <mesh position={[0, h / 2 - bezel - 0.055, d / 2 + 0.004]} rotation={[0, 0, Math.PI / 2]} scale={[1, 1, 0.1]}>
          <capsuleGeometry args={[0.03, (w - bezel * 2) * 0.31 - 0.06, 8, 16]} />
          <meshBasicMaterial color="#000" />
        </mesh>
      )}
      {buttons && (
        <>
          <mesh material={btnMat} position={[-w / 2 - 0.004, h * 0.27, 0]}><boxGeometry args={[0.012, 0.07, d * 0.5]} /></mesh>
          <mesh material={btnMat} position={[-w / 2 - 0.004, h * 0.15, 0]}><boxGeometry args={[0.012, 0.13, d * 0.5]} /></mesh>
          <mesh material={btnMat} position={[-w / 2 - 0.004, h * 0.04, 0]}><boxGeometry args={[0.012, 0.13, d * 0.5]} /></mesh>
          <mesh material={btnMat} position={[w / 2 + 0.004, h * 0.12, 0]}><boxGeometry args={[0.012, 0.2, d * 0.5]} /></mesh>
        </>
      )}
    </group>
  );
}

/** A rectangle with round corners on the left (rl) and on the right (rr), centred on 0. */
function sideShape(w: number, h: number, rl: number, rr: number) {
  const s = new THREE.Shape();
  const x = -w / 2, y = -h / 2;
  s.moveTo(x + rl, y); s.lineTo(x + w - rr, y);
  if (rr) s.quadraticCurveTo(x + w, y, x + w, y + rr);
  s.lineTo(x + w, y + h - rr);
  if (rr) s.quadraticCurveTo(x + w, y + h, x + w - rr, y + h);
  s.lineTo(x + rl, y + h);
  if (rl) s.quadraticCurveTo(x, y + h, x, y + h - rl);
  s.lineTo(x, y + rl);
  if (rl) s.quadraticCurveTo(x, y, x + rl, y);
  return s;
}

/** The same shape as a flat screen, with UVs from 0 to 1. */
function sideScreen(w: number, h: number, rl: number, rr: number) {
  const g = new THREE.ShapeGeometry(sideShape(w, h, rl, rr), 12);
  const pos = g.attributes.position as THREE.BufferAttribute;
  const uv = new Float32Array(pos.count * 2);
  for (let i = 0; i < pos.count; i++) { uv[i * 2] = (pos.getX(i) + w / 2) / w; uv[i * 2 + 1] = (pos.getY(i) + h / 2) / h; }
  g.setAttribute('uv', new THREE.BufferAttribute(uv, 2));
  return g;
}

/** A device half: flat body, round corners only away from the hinge. Front face at z = 0. */
function sideBody(w: number, h: number, d: number, rl: number, rr: number) {
  const bev = 0.008;
  const g = new THREE.ExtrudeGeometry(sideShape(w - bev * 2, h - bev * 2, Math.max(0, rl - bev), Math.max(0, rr - bev)), {
    depth: d - bev * 2, bevelEnabled: true, bevelThickness: bev, bevelSize: bev, bevelSegments: 3, curveSegments: 16,
  });
  g.translate(0, 0, -d + bev);
  return g;
}

/**
 * The iPhone Duo, shaped from Xcode's own Duo simulator (outer screen 466 x 678 pt, inner 1780 x 1252).
 * It opens like a book. Closed, the left half lies on the right half: its back shows the outer screen,
 * and the hinge spine is on the left. Open, the two halves make one wide screen with a thin crease.
 */
function Duo({ inner, outer, fold }: { inner: THREE.Texture; outer: THREE.Texture; fold: React.MutableRefObject<number> }) {
  const W = 1.07, H = 1.5, D = 0.04, R = 0.17, B = 0.03;
  const SW = W - B, SH = H - B * 2; // a screen half: bezel on the outer edge only, none at the hinge
  const hinge = useRef<THREE.Group>(null);
  const root = useRef<THREE.Group>(null);
  const spine = useRef<THREE.Mesh>(null);
  // The inner screen is a canvas: while the Duo unfolds the app still shows its one-column layout
  // (the outer screen's) in the middle; once open, it moves to the two-pane layout, as the app does.
  const reduce = typeof window !== 'undefined' && matchMedia('(prefers-reduced-motion: reduce)').matches;
  const relayout = useRef({ k: reduce ? 1 : 0, drawn: -1 });
  const screen = useMemo(() => {
    const wide = inner.image as HTMLImageElement, one = outer.image as HTMLImageElement;
    const c = document.createElement('canvas');
    c.width = wide.width; c.height = wide.height;
    const ctx = c.getContext('2d')!;
    const tex = new THREE.CanvasTexture(c);
    tex.colorSpace = THREE.SRGBColorSpace; tex.anisotropy = 8;
    const draw = (k: number) => {
      const e = k * k * (3 - 2 * k);
      ctx.globalAlpha = 1;
      ctx.fillStyle = '#F0F0F0'; // the app's background, on both shots
      ctx.fillRect(0, 0, c.width, c.height);
      if (e < 1) {
        const h = c.height * (1 + e * 0.08), w = (one.width / one.height) * h;
        ctx.globalAlpha = 1 - e;
        ctx.drawImage(one, (c.width - w) / 2, (c.height - h) / 2, w, h);
      }
      if (e > 0) {
        const sc = 0.96 + e * 0.04, w = c.width * sc, h = c.height * sc;
        ctx.globalAlpha = e;
        ctx.drawImage(wide, (c.width - w) / 2, (c.height - h) / 2, w, h);
      }
      tex.needsUpdate = true;
    };
    return { tex, draw };
  }, [inner, outer]);
  const [left, right] = useMemo(() => {
    const a = screen.tex.clone(), b = screen.tex.clone();
    a.repeat.set(0.5, 1); a.offset.set(0, 0); b.repeat.set(0.5, 1); b.offset.set(0.5, 0);
    a.needsUpdate = b.needsUpdate = true;
    return [a, b];
  }, [screen]);
  const geo = useMemo(() => ({
    bodyL: sideBody(W, H, D, R, 0),
    bodyR: sideBody(W, H, D, 0, R),
    scrL: sideScreen(SW, SH, R - B, 0),
    scrR: sideScreen(SW, SH, 0, R - B),
    // Seen from the back the halves swap sides, so the outer screen's round corners are on its right.
    out: sideScreen(W - B * 2.6, SH, 0, R - B),
  }), [SW, SH]);
  const mats = useMemo(() => [left, right, outer].map((t) => new THREE.MeshBasicMaterial({ map: t, toneMapped: false })), [left, right, outer]);
  const btn = useMemo(() => new THREE.MeshStandardMaterial({ color: '#2a2a2e', metalness: 0.7, roughness: 0.3 }), []);

  useFrame((_, dt) => {
    const open = fold.current; // 0 closed .. 1 open
    // Relayout: starts when the hinge is nearly flat, takes 0.6 s; closing past halfway resets it.
    const r = relayout.current;
    if (!reduce) r.k = open > 0.93 ? Math.min(1, r.k + dt / 0.6) : open < 0.5 ? 0 : r.k;
    if (r.k !== r.drawn) { r.drawn = r.k; screen.draw(r.k); left.needsUpdate = right.needsUpdate = true; }
    if (hinge.current) hinge.current.rotation.y = Math.PI * (1 - open);
    if (root.current) root.current.position.x = -(W / 2) * (1 - open);
    if (spine.current) { const c = 1 - open; spine.current.scale.set(c, 1, c); spine.current.visible = c > 0.02; }
  });

  return (
    <group ref={root}>
      {/* right half stays still; the buttons sit on it, as in the simulator's frame */}
      <group position={[W / 2, 0, 0]}>
        <mesh geometry={geo.bodyR} material={body} />
        <mesh geometry={geo.scrR} material={mats[1]} position={[-B / 2, 0, 0.002]} />
        <mesh material={btn} position={[-W / 2 + W * 0.43, H / 2 + 0.006, -D / 2]}><boxGeometry args={[W * 0.12, 0.014, D * 0.55]} /></mesh>
        <mesh material={btn} position={[-W / 2 + W * 0.6, H / 2 + 0.006, -D / 2]}><boxGeometry args={[W * 0.12, 0.014, D * 0.55]} /></mesh>
        <mesh material={btn} position={[W / 2 + 0.006, H / 2 - H * 0.32, -D / 2]}><boxGeometry args={[0.014, H * 0.14, D * 0.55]} /></mesh>
      </group>
      {/* left half turns on the hinge at the screen's edge and closes over the right half */}
      <group ref={hinge}>
        <group position={[-W / 2, 0, 0]}>
          <mesh geometry={geo.bodyL} material={body} />
          <mesh geometry={geo.scrL} material={mats[0]} position={[B / 2, 0, 0.002]} />
          <mesh geometry={geo.out} material={mats[2]} position={[-B * 0.3, 0, -D - 0.002]} rotation={[0, Math.PI, 0]} />
        </group>
      </group>
      {/* the hinge spine, seen only when closed */}
      <mesh ref={spine} material={body} rotation={[0, 0, 0]}>
        <cylinderGeometry args={[D, D, H - 0.06, 24, 1, false, Math.PI, Math.PI]} />
      </mesh>
      {/* the crease */}
      <mesh position={[0, 0, 0.004]}>
        <planeGeometry args={[0.02, SH]} />
        <meshBasicMaterial color="#000" transparent opacity={0.08} />
      </mesh>
    </group>
  );
}

type Layout = { ipad: [number, number, number]; phone: [number, number, number]; duo: [number, number, number]; width: number };
const WIDE: Layout = { ipad: [-2.15, 0.05, -0.4], phone: [2.45, -0.05, -0.2], duo: [0.25, -0.15, 0.5], width: 5.9 };
const TALL: Layout = { ipad: [-0.55, 0.75, -0.9], phone: [1.25, 0.45, -0.3], duo: [0.1, -1.05, 0.5], width: 3.5 };

function Scene({ screens, progress, onFold }: { screens: { ipad: string; phone: string; duoOpen: string; duoClosed: string }; progress: MotionValue<number>; onFold: (open: boolean) => void }) {
  const [ipad, phone, duoOpen, duoClosed] = useTexture([screens.ipad, screens.phone, screens.duoOpen, screens.duoClosed]);
  useEffect(() => { [ipad, phone, duoOpen, duoClosed].forEach((t) => { t.colorSpace = THREE.SRGBColorSpace; t.anisotropy = 8; t.needsUpdate = true; }); }, [ipad, phone, duoOpen, duoClosed]);
  const { camera, size, gl } = useThree();
  const layout = size.width / size.height < 1.2 ? TALL : WIDE;
  const fold = useRef(0);
  const lastOpen = useRef(false);
  const scene = useRef<THREE.Group>(null);
  const ipadRef = useRef<THREE.Group>(null), phoneRef = useRef<THREE.Group>(null), duoRef = useRef<THREE.Group>(null);
  const mouse = useRef<{ x: number; y: number } | null>(null);
  const reduce = typeof window !== 'undefined' && matchMedia('(prefers-reduced-motion: reduce)').matches;

  useEffect(() => {
    const move = (e: PointerEvent) => { mouse.current = e.pointerType === 'touch' ? null : { x: e.clientX, y: e.clientY }; };
    window.addEventListener('pointermove', move, { passive: true });
    return () => window.removeEventListener('pointermove', move);
  }, []);

  // Fit the layout's width to the canvas.
  useEffect(() => {
    const cam = camera as THREE.PerspectiveCamera;
    const half = Math.tan(THREE.MathUtils.degToRad(cam.fov / 2));
    const zW = layout.width / 2 / (half * (size.width / size.height));
    const zH = (layout === TALL ? 3.6 : 3.1) / 2 / half;
    cam.position.set(0, 0, Math.max(zW, zH));
    cam.updateProjectionMatrix();
  }, [camera, size, layout]);

  useFrame((state, dt) => {
    const p = progress.get();
    // Stay closed while the panel comes in; open once it is near the middle of the screen.
    const target = reduce ? 1 : THREE.MathUtils.clamp((p - 0.44) / 0.16, 0, 1);
    const k = 1 - Math.pow(0.002, dt);
    fold.current = ease(fold.current, target, k * 0.8);
    const open = fold.current > 0.5;
    if (open !== lastOpen.current) { lastOpen.current = open; onFold(open); }
    // Scroll turns the group a little; a nearby mouse adds a small tilt.
    let mx = 0, my = 0;
    const m = mouse.current;
    if (m && !reduce) {
      const r = gl.domElement.getBoundingClientRect();
      const nx = ((m.x - r.left) / r.width) * 2 - 1, ny = ((m.y - r.top) / r.height) * 2 - 1;
      const inside = Math.max(0, 1 - Math.max(0, Math.hypot(nx, ny) - 1) * 1.5);
      mx = THREE.MathUtils.clamp(nx, -1, 1) * inside; my = THREE.MathUtils.clamp(ny, -1, 1) * inside;
    }
    const t = reduce ? 0 : state.clock.elapsedTime;
    if (scene.current) {
      scene.current.rotation.y = ease(scene.current.rotation.y, (reduce ? 0 : (p - 0.5) * 0.35) + mx * 0.18, k);
      scene.current.rotation.x = ease(scene.current.rotation.x, 0.06 + my * 0.1, k);
    }
    if (ipadRef.current) { ipadRef.current.rotation.y = 0.32; ipadRef.current.position.y = layout.ipad[1] + Math.sin(t * 0.7) * 0.03; }
    if (phoneRef.current) { phoneRef.current.rotation.y = -0.38; phoneRef.current.position.y = layout.phone[1] + Math.sin(t * 0.8 + 1) * 0.03; }
    if (duoRef.current) { duoRef.current.rotation.x = -0.12; duoRef.current.position.y = layout.duo[1] + Math.sin(t * 0.75 + 2) * 0.03; }
  });

  return (
    <group ref={scene}>
      <group ref={ipadRef} position={layout.ipad}>
        <Slab tex={ipad} w={1.98} h={2.58} d={0.05} r={0.11} bezel={0.06} />
      </group>
      <group ref={phoneRef} position={layout.phone}>
        <Slab tex={phone} w={0.72} h={1.5} d={0.06} r={0.11} bezel={0.03} island buttons />
      </group>
      <group ref={duoRef} position={layout.duo}>
        <Duo inner={duoOpen} outer={duoClosed} fold={fold} />
      </group>
      <ContactShadows position={[0, layout === TALL ? -1.95 : -1.45, 0]} opacity={0.45} scale={9} blur={2.8} far={3} color="#000" />
    </group>
  );
}

export function DevicesCanvas({ className, ...p }: { className?: string; screens: { ipad: string; phone: string; duoOpen: string; duoClosed: string }; progress: MotionValue<number>; onFold: (open: boolean) => void }) {
  return (
    <Canvas className={className} dpr={[1, 2]} camera={{ position: [0, 0, 8], fov: 26 }} gl={{ antialias: true, alpha: true }} style={{ pointerEvents: 'none' }}>
      <Suspense fallback={null}>
        <Studio tint="#A9A9B4" />
        <Scene {...p} />
      </Suspense>
    </Canvas>
  );
}
