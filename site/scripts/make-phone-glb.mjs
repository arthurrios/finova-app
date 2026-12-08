// Builds public/models/phone.glb: a generic modern phone (no brand), made from primitives.
// Mesh names the site relies on: "Screen" (UVs 0..1, gets the app screenshot), "Frame", "Glass".
// Run: node scripts/make-phone-glb.mjs
import * as THREE from 'three';
import { GLTFExporter } from 'three/examples/jsm/exporters/GLTFExporter.js';
import { writeFileSync } from 'node:fs';

globalThis.FileReader = class {
  readAsArrayBuffer(blob) { blob.arrayBuffer().then((b) => { this.result = b; this.onloadend?.(); this.onload?.({ target: this }); }); }
  readAsDataURL(blob) { blob.arrayBuffer().then((b) => { this.result = 'data:application/octet-stream;base64,' + Buffer.from(b).toString('base64'); this.onloadend?.(); }); }
};

const rr = (w, h, r) => {
  const s = new THREE.Shape(); const x = -w / 2, y = -h / 2;
  s.moveTo(x + r, y); s.lineTo(x + w - r, y); s.quadraticCurveTo(x + w, y, x + w, y + r);
  s.lineTo(x + w, y + h - r); s.quadraticCurveTo(x + w, y + h, x + w - r, y + h);
  s.lineTo(x + r, y + h); s.quadraticCurveTo(x, y + h, x, y + h - r);
  s.lineTo(x, y + r); s.quadraticCurveTo(x, y, x + r, y); return s;
};
const normUV = (g) => {
  g.computeBoundingBox(); const b = g.boundingBox; const p = g.attributes.position; const uv = [];
  for (let i = 0; i < p.count; i++) uv.push((p.getX(i) - b.min.x) / (b.max.x - b.min.x), (p.getY(i) - b.min.y) / (b.max.y - b.min.y));
  g.setAttribute('uv', new THREE.Float32BufferAttribute(uv, 2)); return g;
};

const SCREEN_H = 1.45, SCREEN_W = SCREEN_H * (1206 / 2622), BEZEL = 0.028;
const W = SCREEN_W + BEZEL * 2, H = SCREEN_H + BEZEL * 2, D = 0.07, R = 0.115;
const root = new THREE.Group(); root.name = 'Phone';

const frameMat = new THREE.MeshStandardMaterial({ name: 'Titanium', color: 0x2a2a2c, metalness: 0.9, roughness: 0.32 });
const body = new THREE.ExtrudeGeometry(rr(W - 0.02, H - 0.02, R - 0.01), { depth: D, bevelEnabled: true, bevelThickness: 0.012, bevelSize: 0.01, bevelSegments: 8, curveSegments: 24 });
body.translate(0, 0, -D / 2);
const frame = new THREE.Mesh(body, frameMat); frame.name = 'Frame'; root.add(frame);

const glassMat = new THREE.MeshStandardMaterial({ name: 'Glass', color: 0x050505, metalness: 0.2, roughness: 0.08 });
const glass = new THREE.Mesh(new THREE.ShapeGeometry(rr(W - 0.012, H - 0.012, R - 0.006), 24), glassMat); glass.name = 'Glass';
glass.position.z = D / 2 + 0.0125; root.add(glass);

const screenMat = new THREE.MeshBasicMaterial({ name: 'ScreenMat', color: 0xf9fbf9 });
const screen = new THREE.Mesh(normUV(new THREE.ShapeGeometry(rr(SCREEN_W, SCREEN_H, R - BEZEL), 24)), screenMat); screen.name = 'Screen';
screen.position.z = D / 2 + 0.0132; root.add(screen);

const island = new THREE.Mesh(new THREE.ShapeGeometry(rr(0.2, 0.058, 0.029), 16), new THREE.MeshBasicMaterial({ name: 'Island', color: 0x000000 }));
island.name = 'Island'; island.position.set(0, SCREEN_H / 2 - 0.055, D / 2 + 0.014); root.add(island);

const backMat = new THREE.MeshStandardMaterial({ name: 'Back', color: 0x1c1c1e, metalness: 0.3, roughness: 0.55 });
const back = new THREE.Mesh(new THREE.ShapeGeometry(rr(W - 0.012, H - 0.012, R - 0.006), 24), backMat); back.name = 'Back';
back.position.z = -D / 2 - 0.0125; back.rotation.y = Math.PI; root.add(back);

const bump = new THREE.Mesh(new THREE.ExtrudeGeometry(rr(0.3, 0.3, 0.07), { depth: 0.012, bevelEnabled: true, bevelThickness: 0.004, bevelSize: 0.004, bevelSegments: 4 }), frameMat);
bump.name = 'CameraBump'; bump.position.set(-W / 2 + 0.2, H / 2 - 0.2, -D / 2 - 0.028); root.add(bump);
const lensMat = new THREE.MeshStandardMaterial({ name: 'Lens', color: 0x0a0a0c, metalness: 0.6, roughness: 0.1 });
for (const [x, y] of [[-0.065, 0.065], [-0.065, -0.065], [0.07, 0]]) {
  const lens = new THREE.Mesh(new THREE.CylinderGeometry(0.048, 0.05, 0.02, 32), lensMat); lens.rotation.x = Math.PI / 2;
  lens.position.set(-W / 2 + 0.2 + x, H / 2 - 0.2 + y, -D / 2 - 0.034); lens.name = 'Lens'; root.add(lens);
}
for (const [y, h, side] of [[0.33, 0.07, -1], [0.2, 0.12, -1], [0.05, 0.12, -1], [0.22, 0.2, 1]]) {
  const b = new THREE.Mesh(new THREE.BoxGeometry(0.012, h, 0.03), frameMat); b.name = 'Button';
  b.position.set(side * (W / 2 + 0.004), y, 0); root.add(b);
}

const scene = new THREE.Scene(); scene.add(root);
new GLTFExporter().parse(scene, (glb) => {
  writeFileSync(new URL('../public/models/phone.glb', import.meta.url), Buffer.from(glb));
  console.log('phone.glb', glb.byteLength, 'bytes', { W: W.toFixed(3), H: H.toFixed(3) });
}, (e) => { console.error(e); process.exit(1); }, { binary: true });
