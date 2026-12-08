// Builds public/models/logo.glb: the app mark (two slanted cards) as soft 3D slabs.
// Meshes: "Back" (past month) and "Front" (month ahead). Run: node scripts/make-logo-glb.mjs
import * as THREE from 'three';
import { GLTFExporter } from 'three/examples/jsm/exporters/GLTFExporter.js';
import { writeFileSync } from 'node:fs';

globalThis.FileReader = class {
  readAsArrayBuffer(blob) { blob.arrayBuffer().then((b) => { this.result = b; this.onloadend?.(); this.onload?.({ target: this }); }); }
};

// Same points as components/Logo.tsx, in a 144 grid; y flipped, centred, scaled to ~2 units.
const BACK = [[47, 23], [103, 23], [65, 88], [9, 88]];
const FRONT = [[94, 55], [136, 55], [96, 120], [40, 120], [52, 95], [67, 95]];
const toV = ([x, y]) => new THREE.Vector2((x - 72) / 60, (72 - y) / 60);

// Rounded polygon: cut each corner with a small quadratic curve.
function rounded(points, r) {
  const v = points.map(toV); const s = new THREE.Shape();
  v.forEach((p, i) => {
    const prev = v[(i - 1 + v.length) % v.length], next = v[(i + 1) % v.length];
    const a = p.clone().add(prev.clone().sub(p).setLength(Math.min(r, prev.distanceTo(p) / 2)));
    const b = p.clone().add(next.clone().sub(p).setLength(Math.min(r, next.distanceTo(p) / 2)));
    if (i === 0) s.moveTo(a.x, a.y); else s.lineTo(a.x, a.y);
    s.quadraticCurveTo(p.x, p.y, b.x, b.y);
  });
  s.closePath(); return s;
}
const slab = (pts, name, color, z) => {
  const g = new THREE.ExtrudeGeometry(rounded(pts, 0.07), { depth: 0.16, bevelEnabled: true, bevelThickness: 0.05, bevelSize: 0.04, bevelSegments: 6, curveSegments: 8 });
  g.translate(0, 0, -0.08 + z); g.computeVertexNormals();
  const m = new THREE.Mesh(g, new THREE.MeshStandardMaterial({ name, color, metalness: 0.1, roughness: 0.25 })); m.name = name; return m;
};
const root = new THREE.Group(); root.name = 'Mark';
root.add(slab(BACK, 'Back', 0x7a2f7c, -0.12));
root.add(slab(FRONT, 'Front', 0xda4bdd, 0.12));
const scene = new THREE.Scene(); scene.add(root);
new GLTFExporter().parse(scene, (glb) => {
  writeFileSync(new URL('../public/models/logo.glb', import.meta.url), Buffer.from(glb));
  console.log('logo.glb', glb.byteLength, 'bytes');
}, (e) => { console.error(e); process.exit(1); }, { binary: true });
