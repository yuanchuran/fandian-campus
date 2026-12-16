import type { Metadata } from 'next';
import './globals.css';
export const metadata: Metadata = {title:'饭点 · 校园食堂指南',description:'发现校园好饭，分享用餐体验。'};
export default function RootLayout({children}:{children:React.ReactNode}) {return <html lang="zh-CN"><body>{children}</body></html>}
