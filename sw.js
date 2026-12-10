// Service worker minimo: rende il sito installabile e mostra l'ultima versione vista se manca la rete.
// Pagine: prima la rete (così ogni aggiornamento arriva subito), poi la copia salvata.
// Database (supabase.co) e altri siti: mai in cache.
var CACHE='pn-v2';
self.addEventListener('install',function(e){self.skipWaiting();e.waitUntil(caches.open(CACHE).then(function(c){return c.addAll(['/','/staff.html','/icons/icon-192.png','/icons/staff-192.png'])}))});
self.addEventListener('activate',function(e){e.waitUntil(caches.keys().then(function(k){return Promise.all(k.filter(function(n){return n!==CACHE}).map(function(n){return caches.delete(n)}))}).then(function(){return self.clients.claim()}))});
self.addEventListener('fetch',function(e){var r=e.request,u=new URL(r.url);
  if(r.method!=='GET'||u.origin!==location.origin)return;
  e.respondWith(fetch(r).then(function(res){if(res.ok){var cp=res.clone();caches.open(CACHE).then(function(c){c.put(r,cp)})}return res}).catch(function(){return caches.match(r,{ignoreSearch:true}).then(function(m){return m||caches.match('/')})}))});

// Notifiche push
self.addEventListener('push',function(e){var d={};try{d=e.data?e.data.json():{}}catch(x){d={body:e.data&&e.data.text()}}
  e.waitUntil(self.registration.showNotification(d.title||'Porta Neola',{body:d.body||'',icon:d.icon||'/icons/icon-192.png',badge:'/icons/badge-96.png',tag:d.tag||undefined,data:{url:d.url||'/'}}))});
self.addEventListener('notificationclick',function(e){e.notification.close();var url=new URL((e.notification.data&&e.notification.data.url)||'/',location.origin).href;
  e.waitUntil(self.clients.matchAll({type:'window',includeUncontrolled:true}).then(function(ws){for(var i=0;i<ws.length;i++){var w=ws[i];if(w.url.indexOf(location.origin)===0&&'focus' in w){if(w.navigate&&w.url!==url)w.navigate(url);return w.focus()}}return self.clients.openWindow(url)}))});
