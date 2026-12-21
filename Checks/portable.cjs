// Windows preflight. Independent numeric model, not execution of the MSL.
const assert = require("node:assert/strict");
const fs = require("node:fs");
const src = name => fs.readFileSync("Phase00/"+name,"utf8");
const metal = src("Trace.metal"), gpu = src("GPU.swift");
for (const entry of ["hardware","denseGrid","hierarchy","batches","primary","surfacePass"]) {
  assert(metal.includes(" "+entry+"(") && gpu.includes('"'+entry+'"'));
}
for (let i=0;i<=6;i++) {
  assert(metal.includes("buffer("+i+")") && gpu.includes((i===6 ? "bufferIndex:" : "index:")+i+")"));
}
assert(!src("project.yml").includes("com.medalightrt.app"));
assert(src("project.yml").includes("com.medalightrt.phase00.v12"));
for (const n of [32,64,96]) {
  const offsets = new Set();
  const index = (x,y,z,b) => x+b*(y+b*z);
  for (let z=0;z<n;z++) for (let y=0;y<n;y++) for (let x=0;x<n;x++) {
    offsets.add(64*index(x>>2,y>>2,z>>2,n/4)+index(x%4,y%4,z%4,4));
  }
  assert.equal(offsets.size,n**3);
  assert.equal(Math.max(...[...offsets].slice(-64)),n**3-1);
}
// Compare plane events with cell stepping for an axis-aligned ray, including
// interior starts, adjacent occupied cells, zero-length gaps and empty bricks.
const axes = Array.from({length:64},(_,x)=>+(x<3 || x===24 || x>=36 && x<=41 || x===63));
const outside = x => x<0 || x>=64;
const events = Array.from({length:65},(_,x)=>x).filter(x=>(axes[x]||0)!==(axes[x-1]||0));
let cases = 0;
for (let q=-4;q<=260;q++) for (const d of [-1,1]) for (const reach of [1,8,128]) {
  const o=q/4;
  const expected=Math.min(...events.map(x=>(x-o)*d).filter(t=>t>=0.0001 && t<=reach));
  for (const masks of [false,true]) {
    let t=Math.max(.0001,(d>0 ? -o : o-64)), prev=0, hit=Infinity;
    while (t<=reach) {
      const x=d>0 ? Math.floor(o+t) : Math.ceil(o-t)-1;
      const cell=axes[x]||0;
      if (t>.0001 && prev!==cell) {hit=t;break;}
      if (outside(x)) break;
      let span=1;
      if (masks) for (const s of [4,16]) {
        const lo=x & -s;
        if (!axes.slice(lo,lo+s).some(Boolean)) span=s;
      }
      t=((x & -span)+(d>0 ? span : 0)-o)*d;
      prev=cell;
    }
    assert.equal(hit,expected);
    cases++;
  }
}
console.log("PASS bindings, namespace, three mask layouts and",cases,"axis model cases");
