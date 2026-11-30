/* ---- ticket flow (the same code runs on the manager page and the team page) ---- */
const FD=D.flow||null,PRD=D.prs||null,FDAY=['Sun','Mon','Tue','Wed','Thu','Fri','Sat'],FLB=D.baseUrl||'';
const FLT={},FLCH={},flFix=s=>String(s==null?'':s).replace(/â€¦/g,'…');
(function(){if(!FD)return;const S=FD.dict;if(PRD&&PRD.checked)PRD.checked.forEach(k=>{FLCH[k]=1});
  FD.tickets.forEach(t=>{const ev=e=>({at:e[0],from:S[e[1]],to:S[e[2]],by:S[e[3]]});
    FLT[t.k]={key:t.k,summary:flFix(t.s),type:S[t.ty],priority:S[t.p],assignee:S[t.a],status:S[t.st],created:t.c,comp:S[t.cp],customer:!!t.cu,versions:t.v?t.v.split(','):[],flow:t.f.map(ev),asg:t.g.map(ev),ver:t.r.map(ev),wl:t.w.map(e=>({at:e[0],who:S[e[1]],h:e[2]}))}})})();
const FLH=(FD&&FD.teamHours)||{start:'11:00',end:'20:00'},flHm=s=>{const q=String(s).split(':');return+q[0]*60+(+q[1]||0)},FWS=flHm(FLH.start),FWE=flHm(FLH.end),FDAYMIN=FWE-FWS;
const flWorkDay=d=>d.getDay()!==0&&d.getDay()!==6&&!HOL.has(iso(d));
function flMin(a,b){if(b<=a)return 0;let m=0;for(let d=new Date(a.getFullYear(),a.getMonth(),a.getDate());d<=b;d=addD(d,1)){if(!flWorkDay(d))continue;const s=new Date(d.getFullYear(),d.getMonth(),d.getDate(),0,FWS),e=new Date(d.getFullYear(),d.getMonth(),d.getDate(),0,FWE),x=a>s?a:s,y=b<e?b:e;if(y>x)m+=(y-x)/6e4}return Math.round(m)}
const flDurW=m=>m<1?'under 1 min':m<60?m+' min':m<FDAYMIN?Math.floor(m/60)+'h '+String(m%60).padStart(2,'0')+'m':(Math.round(10*m/FDAYMIN)/10)+' working days';
const flDurC=ms=>{const m=Math.round(ms/6e4);return m<60?m+' min':m<1440?Math.floor(m/60)+'h '+String(m%60).padStart(2,'0')+'m':(Math.round(10*m/1440)/10)+' days'};
const flStamp=s=>{const d=new Date(s);return FDAY[d.getDay()]+' '+d.getDate()+' '+MON[d.getMonth()]+' '+String(d.getHours()).padStart(2,'0')+':'+String(d.getMinutes()).padStart(2,'0')};
const FLBC=(D.config&&D.config.board)||D.board||null,FLPAL=['#9aa4b2','#d9534f','#8e6bd6','#d9a021','#6f87b0','#3340b8','#27958a','#e07b1a','#2e9e5b','#2b3340'],FLCOL={};
if(FLBC)FLBC.columns.forEach((c,i)=>c.statuses.forEach(s=>{FLCOL[s.toLowerCase()]=i}));
const flColor=s=>FLPAL[FLCOL[String(s).toLowerCase()]]||'#9aa4b2',flColIdx=s=>FLCOL[String(s).toLowerCase()];
const flKey=k=>'<a class="key" href="'+esc(FLB)+'/browse/'+esc(k)+'" target="_blank" rel="noopener">'+esc(k)+'</a>';
function flFlow(t){const x=t.flow.slice();if(typeof flExtra==='function'){const last=x.length?x[x.length-1].at:t.created;flExtra(t).forEach(e=>{if(e.at>last)x.push(e)})}return x}
function flSegs(t){const now=new Date(),ev=flFlow(t);let cur=ev.length?ev[0].from:t.status,start=new Date(t.created),by='',segs=[];
  ev.forEach(e=>{const at=new Date(e.at);segs.push({s:cur,a:start,b:at,by});cur=e.to;start=at;by=e.by});segs.push({s:cur,a:start,b:null,by});
  return segs.map(g=>({s:g.s,a:g.a,b:g.b,by:g.by,work:flMin(g.a,g.b||now),cal:(g.b||now)-g.a}))}
function flPrFlagList(t){const L=(PRD&&PRD.prs&&PRD.prs[t.key])||[],st=t.status||'',inRev=/^(code review|final review|in review)/i.test(st),late=/^(available for qa|rft)/i.test(st),f=[],pid=p=>String(p.id).replace(/^#/,'');
  if(!FLCH[t.key]&&!L.length)return f;
  if(!L.length&&(inRev||late))f.push('No pull request is linked, but the ticket is in '+st+'.');
  L.forEach(p=>{const rv=p.reviewers||[],ap=rv.filter(r=>r.a);
    if(/open/i.test(p.status)&&late)f.push('PR #'+pid(p)+' is still open but the ticket is in '+st+'.');
    if(/merged/i.test(p.status)&&inRev)f.push('PR #'+pid(p)+' is merged but the ticket is still in '+st+'.');
    if(inRev&&!rv.length&&/open/i.test(p.status))f.push('PR #'+pid(p)+' has no reviewer.');
    if(ap.length&&!p.comments)f.push('PR #'+pid(p)+' was approved with no comments.')});
  return f}
function flPrBlock(t){const L=(PRD&&PRD.prs&&PRD.prs[t.key])||[],f=flPrFlagList(t),pid=p=>String(p.id).replace(/^#/,'');
  if(!FLCH[t.key]&&!L.length)return'<div class="small faint">Pull requests were not checked for this ticket (only tickets in development, review or QA are).</div>';
  return(f.length?'<div class="flwarn">'+f.slice(0,5).map(x=>'<div>'+esc(x)+'</div>').join('')+(f.length>5?'<div>And '+(f.length-5)+' more.</div>':'')+'</div>':'')
   +(L.length?L.map(p=>'<div class="flrow"><a class="key" href="'+esc(p.url)+'" target="_blank" rel="noopener">#'+esc(pid(p))+'</a> '+esc(flFix(p.name))+' <span class="chip">'+esc(p.status)+'</span> <span class="faint small">'+esc(p.repo||'')+' · by '+esc(p.author||'?')+' · '+(p.comments||0)+' comments · reviewers: '+((p.reviewers||[]).map(r=>esc(r.n)+(r.a?' (approved)':'')).join(', ')||'none')+' · updated '+flStamp(p.updated)+'</span></div>').join(''):'<div class="small faint">No pull request is linked to this ticket.</div>')}
function flowPanel(k){const t=FLT[k];if(!t)return'<div class="empty">There is no flow data for '+esc(k)+' in this view. Only tickets from the plan and the last 90 days are included.</div>';
  const segs=flSegs(t),tw=segs.reduce((a,g)=>a+g.work,0),tc=segs.reduce((a,g)=>a+g.cal,0),worst=segs.slice().sort((a,b)=>b.work-a.work)[0],seen={};
  const bar=segs.map(g=>'<i title="'+esc(g.s)+': '+flDurW(g.work)+' working, '+flDurC(g.cal)+' calendar" style="flex:'+Math.max(g.work,tw*.012,1)+' 1 0;background:'+flColor(g.s)+'"></i>').join('');
  const legend=segs.filter(g=>!seen[g.s]&&(seen[g.s]=1)).map(g=>'<span><i style="background:'+flColor(g.s)+'"></i>'+esc(g.s)+'</span>').join('');
  const back=segs.filter((g,i)=>i>0&&flColIdx(g.s)!=null&&flColIdx(segs[i-1].s)!=null&&flColIdx(g.s)<flColIdx(segs[i-1].s)).length,wlh=Math.round(10*t.wl.reduce((a,w)=>a+w.h,0))/10;
  return'<div class="flp"><div class="flh"><div>'+flKey(t.key)+' <b>'+esc(t.summary)+'</b></div><div class="small muted">'+esc(t.status)+' now · '+esc(t.assignee||'unassigned')+' · '+esc(t.priority)+' · '+esc(t.type)+(t.versions.length?' · '+esc(t.versions.join(', ')):'')+(t.comp?' · '+esc(t.comp):'')+'</div></div>'
   +'<div class="flk"><div><b>'+flDurW(tw)+'</b><span>working time since created</span></div><div><b>'+flDurC(tc)+'</b><span>calendar time</span></div><div><b>'+esc(worst.s)+'</b><span>longest stay: '+flDurW(worst.work)+'</span></div><div><b>'+back+'</b><span>times sent back</span></div><div><b>'+t.asg.length+'</b><span>assignee changes</span></div><div><b>'+wlh+'h</b><span>logged in '+t.wl.length+' worklogs</span></div></div>'
   +'<div class="flbar" role="img" aria-label="Time in each status">'+bar+'</div><div class="fllg">'+legend+'</div>'
   +'<div class="flt"><div class="flr flh2"><span>Status</span><span>Entered</span><span>Left</span><span class="n">Working</span><span class="n">Calendar</span><span>Moved in by</span></div>'
   +segs.map(g=>'<div class="flr"><span><i class="dot" style="background:'+flColor(g.s)+'"></i>'+esc(g.s)+'</span><span>'+flStamp(g.a)+'</span><span>'+(g.b?flStamp(g.b):'<b>now</b>')+'</span><span class="n">'+flDurW(g.work)+'</span><span class="n">'+flDurC(g.cal)+'</span><span>'+esc(g.by||'created')+'</span></div>').join('')+'</div>'
   +(t.asg.length?'<div class="fls"><b>Assignee changes</b>'+t.asg.map(e=>'<div>'+flStamp(e.at)+' · '+esc(e.from||'none')+' to '+esc(e.to||'none')+' <span class="faint">by '+esc(e.by)+'</span></div>').join('')+'</div>':'')
   +(t.ver.length?'<div class="fls"><b>Version changes</b>'+t.ver.map(e=>'<div>'+flStamp(e.at)+' · '+esc(e.from||'none')+' to '+esc(e.to||'none')+' <span class="faint">by '+esc(e.by)+'</span></div>').join('')+'</div>':'')
   +(t.wl.length?'<div class="fls"><b>Worklogs</b>'+t.wl.slice(-8).reverse().map(w=>'<div>'+flStamp(w.at)+' · '+esc(w.who)+' logged '+w.h+'h</div>').join('')+(t.wl.length>8?'<div class="faint small">And '+(t.wl.length-8)+' earlier.</div>':'')+'</div>':'')
   +'<div class="fls"><b>Pull requests</b>'+flPrBlock(t)+'</div></div>'}
function flSearch(q){q=String(q||'').trim();if(!q)return[];const u=q.toUpperCase();if(FLT[u])return[FLT[u]];const l=q.toLowerCase();return Object.values(FLT).filter(t=>t.key.toLowerCase().includes(l)||t.summary.toLowerCase().includes(l)).slice(0,12)}
function flEvRow(e,who){return'<div class="fev focus" data-fk="'+esc(e.key)+'" tabindex="0"><span class="faint small">'+flStamp(e.at)+'</span> <a class="key">'+esc(e.key)+'</a> '+(e.type==='status'?'<span class="chip">'+esc(e.from||'new')+'</span> to <span class="chip c-now">'+esc(e.to)+'</span>':'logged '+e.hours+'h')+' <span class="faint small">'+esc(e.by||'')+(who&&e.assignee&&e.assignee!==e.by?' · ticket of '+esc(e.assignee):'')+'</span> <span class="small muted">'+esc((e.summary||'').slice(0,70))+'</span></div>'}
/* ---- leaks view for Live movement (shared) ---- */
const FLPRE=new Set(['backlog','open','to do','reopened','ready for dev','ready for development','selected for development','ready for deployment','future','parking lot','deferred']);
const FLAFQ=FLBC?FLBC.columns.findIndex(c=>/^available/i.test(c.name)):-1;
const flIsPost=s=>{const i=flColIdx(s);return i!=null&&FLAFQ>=0&&i>=FLAFQ};
const LCL=(D.config&&D.config.componentLeads)||D.leads||{},LMROSTER=new Set((D.people||[]).map(p=>p.name)),lmFirst=n=>String(n||'').split(' ')[0];
const LMK={box:['over a time box','hi'],qa:['waiting for QA over 1 day','hi'],back:['sent back','hi'],wl:['moved with no worklog','mid'],hold:['on hold over 3 days','lo'],pr:['pull request problem','hi']},LMSEV={hi:'var(--red)',mid:'var(--amber)',lo:'var(--ink3)'};
const lmHot=t=>(t.versions||[]).some(v=>/^\d+\.\d+\.0\.[1-9]/.test(v));
function flBoxes(t,segs){const cur=segs[segs.length-1],nm=String(cur.s).toLowerCase(),now=new Date(),out=[];
  if(nm==='analysis')out.push({label:'Analysis',limit:60,el:cur.work});
  else if(/^code review(-hotfix)?$/.test(nm))out.push({label:'Code review',limit:120,el:cur.work});
  if(/^(bug|defect)$/i.test(t.type)&&!flIsPost(nm)&&!FLPRE.has(nm)){let start=null;segs.forEach(g=>{const s=g.s.toLowerCase();if(FLPRE.has(s)||flIsPost(s))start=null;else if(s==='analysis'&&!start)start=g.a});
    if(start){let el=flMin(start,now);segs.forEach(g=>{if(g.s.toLowerCase()==='on hold'&&(g.b||now)>start){el-=flMin(g.a<start?start:g.a,g.b||now)}});out.push({label:'Bug to QA',limit:240,el:Math.max(0,el)})}}
  return out.filter(b=>b.el>b.limit)}
function flWlList(t){const x=t.wl.slice();if(typeof flExtraWl==='function')flExtraWl(t).forEach(w=>x.push(w));return x}
const lmHasWl=(t,who,at)=>flWlList(t).some(w=>w.who===who&&new Date(w.at)>=new Date(at.getTime()-2*36e5));
function lmLeaks(t,since){const out=[],segs=flSegs(t),cur=segs[segs.length-1],nm=String(t.status||'').toLowerCase(),prio=/^(blocker|critical|highest|high)$/i.test(t.priority);
  const role=(D.people.find(p=>p.name===t.assignee)||{}).role||'';
  if(/^(Developer|Tech Lead|Lead & Architect)$/.test(role))flBoxes(t,segs).forEach(b=>out.push({k:'box',sev:'hi',text:b.label+' has taken '+flDurW(b.el)+' of working time. The limit is '+flDurW(b.limit)+'.',act:'Ask {lead} what is stopping it.'}));
  if(nm==='available for qa'&&cur.work>FDAYMIN){if(prio)out.push({k:'qa',sev:'hi',text:'Dev finished '+flDurW(cur.work)+' ago and QA has not picked it up.',act:'Ask QA to pick it up.'});else out.push({k:'parked'})}
  if(nm==='on hold'&&cur.work>3*FDAYMIN)out.push({k:'hold',sev:'lo',text:'On hold for '+flDurW(cur.work)+'.',act:'Add the reason as a comment.'});
  flFlow(t).forEach(e=>{const at=new Date(e.at);if(at<since)return;const fi=flColIdx(e.from),ti=flColIdx(e.to);
    if(fi!=null&&ti!=null&&ti<fi&&!/^on hold$/i.test(e.to)&&LMROSTER.has(e.by))out.push({k:'back',sev:'hi',text:'Sent back from '+e.from+' to '+e.to+' ('+flStamp(e.at)+', by '+lmFirst(e.by)+').'});
    if(/^(available for qa|rft|rft-hotfix)$/i.test(e.to)&&LMROSTER.has(e.by)&&!lmHasWl(t,e.by,at))out.push({k:'wl',sev:'mid',text:'Moved to '+e.to+' with no worklog.',act:'Log your time with a note.'})});
  const pr=prio?flPrFlagList(t):[];if(pr.length)out.push({k:'pr',sev:'hi',text:pr[0]+(pr.length>1?' And '+(pr.length-1)+' more.':'')});
  return out}
const lmSince=w=>{const d=new Date();d.setHours(0,0,0,0);if(w==='2d')d.setDate(d.getDate()-1);return d};
function lmModel(tickets,events,o){const since=lmSince(o.win),moved=new Set(),mine=new Set();
  events.forEach(e=>{if(e.type!=='status'||new Date(e.at)<since)return;if(!LMROSTER.has(e.by)&&!LMROSTER.has(e.assignee))return;if(!o.person||e.by===o.person||e.assignee===o.person)moved.add(e.key);if(o.person&&e.by===o.person)mine.add(e.key)});
  const rows=[],counts={},parked=[];
  tickets.forEach(t=>{if(o.person&&t.assignee!==o.person&&!mine.has(t.key))return;
    if(!/analysis|dev in progress|in progress|code review|final review|in review|available for qa|on hold|feedback/i.test(String(t.status))&&!moved.has(t.key)&&!FLCH[t.key])return;
    const L=lmLeaks(t,since),real=L.filter(l=>l.k!=='parked');
    if(!L.length)return;if(!real.length){parked.push(t);return}
    [...new Set(real.map(l=>l.k))].forEach(k=>{counts[k]=(counts[k]||0)+1});
    rows.push({t,L:real,sev:real.some(l=>l.sev==='hi')?'hi':real.some(l=>l.sev==='mid')?'mid':'lo'})});
  const rk={hi:0,mid:1,lo:2};rows.sort((a,b)=>rk[a.sev]-rk[b.sev]||(lmHot(b.t)-lmHot(a.t)));
  return{moved:moved.size,rows,counts,parked}}
function lmRow(r){const t=r.t,segs=flSegs(t),cur=segs[segs.length-1],top=segs.filter((g,i)=>g.work>=5||i===segs.length-1),shown=top.slice(-6),skipped=segs.length-shown.length,mx=Math.max.apply(null,shown.map(g=>g.work).concat([1])),boxes=flBoxes(t,segs).length>0;
  const tbl=shown.map((g,i)=>{const now=i===shown.length-1,over=now&&boxes;return'<div class="lm-g'+(now?' now':'')+(over?' over':'')+'"><span class="lm-sn"><i class="lm-dot" style="background:'+flColor(g.s)+'"></i>'+esc(g.s)+(now?'<em>now</em>':'')+'</span><span class="lm-sb"><i style="width:'+Math.max(3,Math.round(g.work/mx*100))+'%;background:'+flColor(g.s)+'"></i></span><span class="lm-sd">'+flDurW(g.work)+'</span></div>'}).join('');
  const lead=LCL[t.comp]&&LCL[t.comp]!==t.assignee?lmFirst(LCL[t.comp]):'your lead';
  const tags=[...new Set(r.L.map(l=>l.k))].map(k=>'<span class="lm-tg '+LMK[k][1]+'">'+esc(LMK[k][0])+'</span>').join('');
  return'<details class="lm-r2"><summary><i class="lm-dot" style="background:'+LMSEV[r.sev]+'"></i>'+flKey(t.key)+'<span class="lm-sm">'+esc(t.summary)+'</span><span class="lm-who">'+esc(lmFirst(t.assignee)||'unassigned')+'</span><span class="lm-cur'+(boxes?' over':'')+'"><i class="lm-dot" style="background:'+flColor(cur.s)+'"></i>'+esc(cur.s)+' '+flDurW(cur.work)+'</span><span class="lm-tgs">'+tags+'</span></summary><div class="lm-d"><div class="lm-cap">Time spent in each status (working hours)</div><div class="lm-gt">'+tbl+'</div>'+(skipped>0?'<div class="lm-more">+ '+skipped+' earlier or very short stop'+(skipped===1?'':'s')+'</div>':'')+'<div class="lm-a '+r.sev+'">'+r.L.map(l=>'<div>'+esc(l.text)+(l.act?' '+esc(l.act.replace('{lead}',lead)):'')+'</div>').join('')+'</div><button class="lm-full" data-fk="'+esc(t.key)+'">Full timeline and pull requests</button></div></details>'}function lmGroups(rows){const g={};rows.forEach(r=>{const c=r.t.comp||'No component';(g[c]=g[c]||[]).push(r)});return Object.keys(g).map(c=>({c,rows:g[c],hi:g[c].filter(r=>r.sev==='hi').length})).sort((a,b)=>(a.c==='No component')-(b.c==='No component')||b.hi-a.hi||b.rows.length-a.rows.length)}
function lmList(rows){return lmGroups(rows).map((g,n)=>{const ld=LCL[g.c],k={};g.rows.forEach(r=>[...new Set(r.L.map(l=>l.k))].forEach(x=>{k[x]=(k[x]||0)+1}));
  const sum=Object.keys(k).map(x=>'<span class="lm-tg '+LMK[x][1]+'">'+k[x]+' '+esc(LMK[x][0])+'</span>').join('');
  return'<details class="lm-grp"'+(n===0?' open':'')+'><summary><b>'+esc(g.c.replace(/^POD_/,'').replace(/_/g,' '))+'</b><span class="lm-gn">'+g.rows.length+' ticket'+(g.rows.length===1?'':'s')+(ld?' · lead '+esc(lmFirst(ld)):'')+'</span><span class="lm-tgs">'+sum+'</span></summary>'+g.rows.map(lmRow).join('')+'</details>'}).join('')}const lmHigh=p=>/^(blocker|critical|highest|high)$/i.test(p||'');
function lmNoPr(person){const R=D.reviewprs;if(!R||!R.items)return'';const now=new Date(),role=n=>((D.people||[]).find(p=>p.name===n)||{}).role||'';
  const base=R.items.filter(i=>i.prCount===0&&i.since&&LMROSTER.has(i.assignee)&&role(i.assignee)!=='BA'&&(!person||i.assignee===person)).map(i=>({i,min:flMin(new Date(i.since),now)})).filter(x=>x.min>=30);
  const hi=base.filter(x=>lmHigh(x.i.priority)).sort((a,b)=>b.min-a.min),lo=base.length-hi.length;
  if(!hi.length)return'<div class="lm-park">No High or Critical ticket is in code review without a pull request.'+(lo?' '+lo+' Medium or Low ticket'+(lo===1?' is':'s are')+' in review with no pull request, parked.':'')+' <span class="faint">Checked '+flStamp(R.generated)+'.</span></div>';
  return'<div class="lm-np"><div class="lm-cap" style="margin:0 0 4px"><b>Code review, but no pull request yet</b> ('+hi.length+') <span class="faint">checked '+flStamp(R.generated)+'</span></div>'+hi.slice(0,15).map(x=>'<div class="lm-npr"><i class="lm-dot" style="background:var(--red)"></i>'+flKey(x.i.key)+'<span class="lm-sm">'+esc(x.i.summary)+'</span><span class="lm-who">'+esc(lmFirst(x.i.assignee))+'</span><span class="lm-cur over">'+esc(x.i.status)+' '+flDurW(x.min)+'</span></div>').join('')+(hi.length>15?'<div class="lm-park">Showing the 15 longest of '+hi.length+'.</div>':'')+(lo?'<div class="lm-park">'+lo+' Medium or Low ticket'+(lo===1?' is':'s are')+' also in review with no pull request, parked.</div>':'')+'</div>'}function lmHtml(m,o){const rows=o.filter?m.rows.filter(r=>r.L.some(l=>l.k===o.filter)):m.rows,when=o.win==='2d'?'since yesterday':'today';
  let h='<p class="lm-s">'+(o.who?'You moved ':'The team moved ')+'<b>'+m.moved+'</b> ticket'+(m.moved===1?'':'s')+' '+when+'. '+(m.rows.length?'<b>'+m.rows.length+'</b> '+(m.rows.length===1?'needs':'need')+' a look.':'Nothing needs a look.')+'</p>';
  h+=lmNoPr(o.person);
  h+='<div class="lm-chips">'+Object.keys(LMK).filter(k=>m.counts[k]).map(k=>'<span class="lm-chip'+(o.filter===k?' on':'')+'" data-lmf="'+k+'" tabindex="0"><i class="lm-dot" style="background:'+LMSEV[LMK[k][1]]+'"></i><b>'+m.counts[k]+'</b> '+LMK[k][0]+'</span>').join('')+'</div>';
  h+=rows.length?'<div class="lm-list">'+lmList(rows.slice(0,60))+(rows.length>60?'<div class="lm-park">Showing the 60 most urgent of '+rows.length+'.</div>':'')+'</div>':'<div class="lm-park">'+(o.filter?'No ticket has this leak.':'Everything is moving within its limits.')+'</div>';
  if(m.parked.length)h+='<div class="lm-park">'+m.parked.length+' Medium and Low ticket'+(m.parked.length===1?' has':'s have')+' waited for QA over a day. Parked, not counted above.</div>';
  return h}
/* ---- end of ticket flow block ---- */