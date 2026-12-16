import { requireChatGPTUser } from '../chatgpt-auth';
import { adminUser } from '../../lib/admin';
import ReviewPanel from './review-panel';
export const dynamic='force-dynamic';
export default async function Admin(){
 await requireChatGPTUser('/admin');
 const user=await adminUser();
 if(!user)return <main style={{padding:40,fontFamily:'sans-serif'}}><h1>暂无管理权限</h1><p>请使用网站管理员账号登录。</p><a href="/signout-with-chatgpt?return_to=%2Fadmin" target="_top">切换账号</a></main>;
 return <ReviewPanel/>;
}
