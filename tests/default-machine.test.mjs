import assert from "node:assert/strict";
import test from "node:test";
import {readFile} from "node:fs/promises";
import {getAvailableDefaultMachineCode,getDefaultMachineCode} from "../app/default-machine.ts";

const machines=[
 {codigo:"REV-01"},
 {codigo:"REV-02"},
 {codigo:"ENR-01"},
 {codigo:"RAMA-01"},
];

test("mapeia exclusivamente os quatro usuários operacionais",()=>{
 assert.equal(getDefaultMachineCode(" prod2.ibicolors@gmail.com "),"REV-01");
 assert.equal(getDefaultMachineCode("PROD3.IBICOLORS@GMAIL.COM"),"REV-02");
 assert.equal(getDefaultMachineCode("prod.ibicolors@gmail.com"),"ENR-01");
 assert.equal(getDefaultMachineCode("prod4.ibicolors@gmail.com"),"RAMA-01");
 assert.equal(getDefaultMachineCode("app.ibicolors@gmail.com"),"");
 assert.equal(getDefaultMachineCode("prod5.ibicolors@gmail.com"),"");
});

test("usa somente máquina ativa carregada e preserva o código canônico",()=>{
 assert.equal(getAvailableDefaultMachineCode("prod2.ibicolors@gmail.com",machines),"REV-01");
 assert.equal(getAvailableDefaultMachineCode("prod2.ibicolors@gmail.com",[{codigo:"rev-01"}]),"rev-01");
 assert.equal(getAvailableDefaultMachineCode("prod2.ibicolors@gmail.com",machines.filter(machine=>machine.codigo!=="REV-01")),"");
 assert.equal(getAvailableDefaultMachineCode("prod4.ibicolors@gmail.com",machines),"RAMA-01");
});

test("telas preservam máquina real, rascunho e escolha manual antes do padrão",async()=>{
 const [individual,grouped]=await Promise.all([
  readFile(new URL("../app/pointing-screen.tsx",import.meta.url),"utf8"),
  readFile(new URL("../app/grouped-pointing.tsx",import.meta.url),"utf8"),
 ]);
 assert.match(individual,/machineSourceRef\.current="open"/);
 assert.match(individual,/machineSourceRef\.current="manual"/);
 assert.doesNotMatch(individual,/setOperationCode\(""\);setMachineCode\(""\)/);
 assert.match(grouped,/savedMachine\|\|defaultMachineCode/);
 assert.match(grouped,/machineSourceRef\.current="group"/);
 assert.match(grouped,/function setMachineCode\(value:string\)\{machineSourceRef\.current="manual"/);
 assert.match(individual,/userEmail=\{effectiveUserEmail\}/);
});
