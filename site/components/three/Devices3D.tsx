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

const body = new THREE.MeshPhysicalMaterial({ color: '#1d1d20', metalness: 0.65, roughness: 0.32, clearcoat: 0.6, clearcoatRoughness: 0.2 });
const ease = (a: number, b: number, k: number) => a + (b - a) * k;

/** A slab device (iPad or iPhone): body, screen, and an island on the phone. */
function Slab({ tex, w, h, d, r, bezel, island }: { tex: THREE.Texture; w: number; h: number; d: number; r: number; bezel: number; island?: boolean }) {
  const geo = useMemo(() => screenGeo(w - bezel * 2, h - bezel * 2, Math.max(0.01, r - bezel * 0.6)), [w, h, r, bezel]);
  const mat = useMemo(() => new THREE.MeshBasicMaterial({ map: tex, toneMapped: false }), [tex]);
  return (
    <group>
      <RoundedBox args={[w, h, d]} radius={r} smoothness={5} material={body} />
      <mesh geometry={geo} material={mat} position={[0, 0, d / 2 + 0.002]} />
      {island && (
        <mesh position={[0, h / 2 - bezel - 0.05, d / 2 + 0.004]}>
          <planeGeometry args={[w * 0.3, 0.055]} />
          <meshBasicMaterial color="#000" />
        </mesh>
      )}
    </group>
  );
}

/**
 * The iPhone Duo: two halves on a vertical hinge. Closed, the right half lies over the left one and
 * shows the outer screen. Open, both halves lie flat and share the inner screen.
 */
function Duo({ inner, outer, fold }: { inner: THREE.Texture; outer: THREE.Texture; fold: React.MutableRefObject<number> }) {
  const W = 1.06, H = 1.5, D = 0.045, R = 0.09, B = 0.03;
  const hinge = useRef<THREE.Group>(null);
  const root = useRef<THREE.Group>(null);
  const [left, right] = useMemo(() => {
    const a = inner.clone(), b = inner.clone();
    a.repeat.set(0.5, 1); a.offset.set(0, 0); b.repeat.set(0.5, 1); b.offset.set(0.5, 0);
    a.needsUpdate = b.needsUpdate = true;
    return [a, b];
  }, [inner]);
  const half = useMemo(() => screenGeo(W - B * 2, H - B * 2, 0.06), []);
  const mats = useMemo(() => [left, right, outer].map((t) => new THREE.MeshBasicMaterial({ map: t, toneMapped: false })), [left, right, outer]);

  useFrame(() => {
    const open = fold.current; // 0 closed .. 1 open
    if (hinge.current) hinge.current.rotation.y = -Math.PI * (1 - open);
    if (root.current) root.current.position.x = (W / 2) * (1 - open);
  });

  return (
    <group ref={root}>
      {/* left half */}
      <group position={[-W / 2, 0, 0]}>
        <RoundedBox args={[W, H, D]} radius={R} smoothness={5} material={body} />
        <mesh geometry={half} material={mats[0]} position={[0, 0, D / 2 + 0.002]} />
      </group>
      {/* right half turns on the hinge at the front edge */}
      <group ref={hinge} position={[0, 0, D / 2]}>
        <group position={[W / 2, 0, -D / 2]}>
          <RoundedBox args={[W, H, D]} radius={R} smoothness={5} material={body} />
          <mesh geometry={half} material={mats[1]} position={[0, 0, D / 2 + 0.002]} />
          <mesh geometry={half} material={mats[2]} position={[0, 0, -D / 2 - 0.002]} rotation={[0, Math.PI, 0]} />
        </group>
      </group>
      {/* the crease */}
      <mesh position={[0, 0, D / 2 + 0.003]}>
        <planeGeometry args={[0.012, H - B * 2]} />
        <meshBasicMaterial color="#000" transparent opacity={0.18} />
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
    const target = reduce ? 1 : THREE.MathUtils.clamp((p - 0.28) / 0.3, 0, 1);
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
        <Slab tex={phone} w={0.72} h={1.5} d={0.06} r={0.11} bezel={0.03} />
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
