import { env } from 'cloudflare:workers';
import { getChatGPTUser } from '../app/chatgpt-auth';
export async function adminUser(){
 const user=await getChatGPTUser();
 const email=(env as unknown as {ADMIN_EMAIL?:string}).ADMIN_EMAIL;
 return user&&email&&user.email.toLowerCase()===email.toLowerCase()?user:null;
}
