const assert=require("assert"),{frames,rank}=require("./metrics");
assert.deepStrictEqual(frames({a:Array(3000).fill(10),b:[30]}),[100,100]);
assert.throws(()=>frames({a:[5,5]}));
let f=frames({a:[...Array(2970).fill(10),...Array(30).fill(20)]});
assert.equal(f[1],50);
let a=[[0,100,80],[1,102,70],[2,60,55]];
let r=a.concat(a.slice().reverse());
assert.equal(rank(r,true)[1],0);
assert.equal(rank(r,false)[1],0);
r[1][1]=110;
assert.equal(rank(r,true)[1],1);
r[5]=[0,90,80];
assert.equal(rank(r,true)[1],-1);
r[5]=[0,100,45];
assert.equal(rank(r,true)[1],-1);
assert.throws(()=>rank(a.concat(a),false));
console.log("9 checks passed");
const vm=require('vm'),src=require('fs').readFileSync('metrics.js','utf8');
function run(op,lines){
 let out=[],i=0;
 vm.runInNewContext(src,{WScript:{Arguments:()=>op,StdIn:{get AtEndOfStream(){return i>=lines.length},ReadLine:()=>lines[i++]},Echo:x=>out.push(x)}});
 return out;
}
assert.deepStrictEqual(run('frames',Array(3000).fill('0xAB 10.0000')),['100 100']);
assert.equal(run('cpu',['0 10 10','1 12 12','2 5 5','2 5 5','1 12 12','0 10 10'])[3],'1');
assert.equal(run('game',['0 100 80','1 102 70','2 60 55','2 60 55','1 102 70','0 100 80'])[3],'0');
console.log('3 stream checks passed');
