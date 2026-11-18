import assert from "node:assert/strict";
import test from "node:test";
import {readFile} from "node:fs/promises";

const read=path=>readFile(new URL(path,import.meta.url),"utf8");

test("desktop mantém sidebar e tablet recebe navegação principal fixa",async()=>{
 const [page,css]=await Promise.all([read("../app/page.tsx"),read("../app/globals.css")]);
 assert.match(page,/className="sidebar"/);
 assert.match(page,/className="tablet-nav"/);
 assert.match(page,/>Painel<\/button>/);
 assert.match(page,/>Apontamento<\/button>/);
 assert.match(page,/>OPs<\/button>/);
 assert.match(page,/>Mais<\/button>/);
 assert.match(css,/\.tablet-nav\{display:none\}/);
 assert.match(css,/@media \(hover:none\) and \(pointer:coarse\),\(max-width:820px\)/);
 assert.match(css,/\.sidebar\{display:none\}/);
 assert.match(css,/\.tablet-nav\{position:fixed/);
 assert.match(css,/z-index:60/);
 assert.match(css,/height:calc\(100dvh - 68px\)/);
});

test("menu Mais mantém opções administrativas condicionadas ao perfil",async()=>{
 const page=await read("../app/page.tsx");
 assert.match(page,/\{isAdmin&&<button role="menuitem"/);
 assert.match(page,/>⚙ Máquinas<\/button>/);
 assert.match(page,/>⌘ Administração<\/button>/);
 assert.match(page,/>◷ Histórico<\/button>/);
 assert.match(page,/aria-current=/);
});
