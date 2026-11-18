export type MachineCodeOption={codigo:string};

const DEFAULT_MACHINE_BY_EMAIL:Record<string,string>={
 "prod2.ibicolors@gmail.com":"REV-01",
 "prod3.ibicolors@gmail.com":"REV-02",
 "prod.ibicolors@gmail.com":"ENR-01",
 "prod4.ibicolors@gmail.com":"RAMA-01",
};

export function getDefaultMachineCode(email?:string|null){
 return DEFAULT_MACHINE_BY_EMAIL[email?.trim().toLowerCase()??""]??"";
}

export function getAvailableDefaultMachineCode(email:string|null|undefined,machines:MachineCodeOption[]){
 const configured=getDefaultMachineCode(email);
 if(!configured)return"";
 return machines.find(machine=>machine.codigo.trim().toUpperCase()===configured)?.codigo??"";
}
