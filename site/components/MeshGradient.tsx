'use client';
import { useEffect, useRef } from 'react';

/**
 * A slow WebGL mesh gradient. Colours are design-system hexes; each one is a soft light that drifts
 * on its own path, and the field is warped by noise so the blend never looks like a straight ramp.
 * Renders at half resolution (it is soft anyway), pauses off screen, and draws one still frame
 * for people who ask for reduced motion.
 */
const VERT = `attribute vec2 p; void main(){ gl_Position = vec4(p,0.,1.); }`;
const FRAG = `
precision highp float;
uniform vec2 res; uniform float t; uniform vec3 c[6]; uniform int n; uniform vec3 base;
// 2D simplex noise (Ashima Arts, MIT)
vec3 permute(vec3 x){ return mod(((x*34.0)+1.0)*x, 289.0); }
float snoise(vec2 v){
  const vec4 C = vec4(0.211324865405187, 0.366025403784439, -0.577350269189626, 0.024390243902439);
  vec2 i = floor(v + dot(v, C.yy)); vec2 x0 = v - i + dot(i, C.xx);
  vec2 i1 = (x0.x > x0.y) ? vec2(1.0,0.0) : vec2(0.0,1.0);
  vec4 x12 = x0.xyxy + C.xxzz; x12.xy -= i1; i = mod(i, 289.0);
  vec3 p = permute(permute(i.y + vec3(0.0, i1.y, 1.0)) + i.x + vec3(0.0, i1.x, 1.0));
  vec3 m = max(0.5 - vec3(dot(x0,x0), dot(x12.xy,x12.xy), dot(x12.zw,x12.zw)), 0.0); m = m*m; m = m*m;
  vec3 x = 2.0 * fract(p * C.www) - 1.0; vec3 h = abs(x) - 0.5; vec3 ox = floor(x + 0.5); vec3 a0 = x - ox;
  m *= 1.79284291400159 - 0.85373472095314 * (a0*a0 + h*h);
  vec3 g; g.x = a0.x * x0.x + h.x * x0.y; g.yz = a0.yz * x12.xz + h.yz * x12.yw; return 130.0 * dot(m, g);
}
void main(){
  vec2 uv = gl_FragCoord.xy / res; float asp = res.x / res.y; vec2 q = vec2(uv.x*asp, uv.y);
  vec2 w = q + 0.22 * vec2(snoise(q*1.3 + t*0.05), snoise(q*1.3 - t*0.04 + 7.0));
  vec3 col = base; float tot = 1.0;
  for (int i = 0; i < 6; i++) {
    if (i >= n) break; float fi = float(i);
    vec2 pt = vec2((0.5 + 0.42*sin(t*0.06*(1.0+fi*0.17) + fi*2.1))*asp, 0.5 + 0.42*cos(t*0.05*(1.0+fi*0.13) + fi*1.7));
    float d = distance(w, pt); float k = exp(-d*d*3.2);
    col += c[i]*k*1.6; tot += k*1.6;
  }
  col /= tot;
  col += (fract(sin(dot(gl_FragCoord.xy, vec2(12.9898,78.233))) * 43758.5453) - 0.5) / 255.0; // dither, no banding
  gl_FragColor = vec4(col, 1.0);
}`;

const hex = (h: string) => [1, 3, 5].map((i) => parseInt(h.slice(i, i + 2), 16) / 255);

export function MeshGradient({ colors, base, speed = 1, className }: { colors: string[]; base: string; speed?: number; className?: string }) {
  const ref = useRef<HTMLCanvasElement>(null);
  useEffect(() => {
    const cv = ref.current!;
    const gl = cv.getContext('webgl', { antialias: false, premultipliedAlpha: false });
    if (!gl) return;
    const sh = (type: number, src: string) => { const s = gl.createShader(type)!; gl.shaderSource(s, src); gl.compileShader(s); return s; };
    const pr = gl.createProgram()!;
    gl.attachShader(pr, sh(gl.VERTEX_SHADER, VERT)); gl.attachShader(pr, sh(gl.FRAGMENT_SHADER, FRAG)); gl.linkProgram(pr); gl.useProgram(pr);
    const buf = gl.createBuffer(); gl.bindBuffer(gl.ARRAY_BUFFER, buf);
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), gl.STATIC_DRAW);
    const loc = gl.getAttribLocation(pr, 'p'); gl.enableVertexAttribArray(loc); gl.vertexAttribPointer(loc, 2, gl.FLOAT, false, 0, 0);
    const u = (k: string) => gl.getUniformLocation(pr, k);
    gl.uniform3fv(u('c'), new Float32Array(colors.slice(0, 6).flatMap(hex)));
    gl.uniform1i(u('n'), Math.min(6, colors.length));
    gl.uniform3fv(u('base'), new Float32Array(hex(base)));

    const reduce = matchMedia('(prefers-reduced-motion: reduce)').matches;
    const size = () => { const r = cv.getBoundingClientRect(); cv.width = Math.max(2, Math.round(r.width * 0.5)); cv.height = Math.max(2, Math.round(r.height * 0.5)); gl.viewport(0, 0, cv.width, cv.height); gl.uniform2f(u('res'), cv.width, cv.height); };
    size();
    const ro = new ResizeObserver(() => { size(); draw(performance.now()); }); ro.observe(cv);
    let visible = true, raf = 0; const t0 = performance.now() - 20000 * Math.random();
    const draw = (now: number) => { gl.uniform1f(u('t'), ((now - t0) / 1000) * speed); gl.drawArrays(gl.TRIANGLES, 0, 3); };
    const loop = (now: number) => { raf = requestAnimationFrame(loop); if (visible) draw(now); };
    const io = new IntersectionObserver(([e]) => (visible = e.isIntersecting)); io.observe(cv);
    if (reduce) draw(t0 + 4000); else raf = requestAnimationFrame(loop);
    return () => { cancelAnimationFrame(raf); io.disconnect(); ro.disconnect(); };
  }, [colors, base, speed]);
  return <canvas ref={ref} className={`mesh ${className ?? ''}`} aria-hidden="true" />;
}

// Palettes from Colors.swift: mainMagenta, gray700, the gradientBlack end (#2D2D2D), gray100/200, brightGreen.
export const PALETTES = {
  night: { base: '#0F0F0F', colors: ['#DA4BDD', '#6E1F70', '#2D2D2D', '#B23BB5', '#160816'] },
  dawn: { base: '#F9FBF9', colors: ['#F5D9F6', '#EFF0EF', '#FBEAFB', '#E8F7EF', '#FFFFFF'] },
  blush: { base: '#F4E2F5', colors: ['#EBC2EE', '#F8ECF9', '#E2A9E6', '#FBF4FB', '#F0D3F2'] },
  bloom: { base: '#1A0A1B', colors: ['#DA4BDD', '#F08BF2', '#5A175C', '#0F0F0F', '#34D399'] },
};
