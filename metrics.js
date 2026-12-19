// ECMAScript 3 for Windows Script Host and Node.js
function mean(a) {
    var sum=0;
    for(var i=0;i<a.length;i++) sum+=a[i];
    return sum/a.length;
}
function frames(groups) {
    var a=[], k;
    for(k in groups) if(groups[k].length>a.length) a=groups[k];
    if(a.length<150 || mean(a)*a.length<24500 || mean(a)*a.length>33000)
        throw Error("Incomplete capture");
    a.sort(function(x,y){return y-x;});
    return [1000/mean(a),1000/mean(a.slice(0,Math.ceil(a.length/100)))];
}
function rank(rows,game){
    var best=-1, peak=0, stats=[], i,j;
    for(i=0;i<3;i++){
        var a=rows[i], b=rows[5-i];
        if(a[0]!=b[0] || a[0]!=i || !(a[1]>0 && b[1]>0 && a[2]>0 && b[2]>0)) throw Error("Invalid pair");
        var m=(a[1]+b[1])/2, l=(a[2]+b[2])/2;
        var noisy=Math.abs(a[1]-b[1])/m>0.08 || (game && Math.abs(a[2]-b[2])/l>0.20);
        stats.push([i,m,l,noisy?1:0]);
        if(m>peak) peak=m;
    }
    // Prefer smoothness among profiles within 3% of peak throughput.
    for(j=0;j<3;j++){
        i=[2,0,1][j];
        if(stats[i][3]) return [stats,-1];
        if(stats[i][1]>=peak*0.97 && (best<0 || (game && stats[i][2]>1.03*stats[best][2]))) best=i;
    }
    return [stats,best];
}
if(typeof WScript!="undefined"){
    var args=WScript.Arguments, input=WScript.StdIn, line, data=[], groups={}, x, f, key;
    while(!input.AtEndOfStream){
        line=input.ReadLine().split(" ");
        if(args(0)=="frames"){
            key="g"+line[0]; x=Number(line[1]);
            if(x>0 && isFinite(x)){
                if(!groups[key]) groups[key]=[];
                groups[key].push(x);
            }
        }else data.push([+line[0],+line[1],+line[2]]);
    }
    if(args(0)=="frames") WScript.Echo(frames(groups).join(" "));
    else {
        f=rank(data,args(0)=="game");
        for(var n=0;n<3;n++) WScript.Echo(f[0][n].join(" "));
        WScript.Echo(f[1]);
    }
}
if(typeof module!="undefined") module.exports={frames:frames,rank:rank};
