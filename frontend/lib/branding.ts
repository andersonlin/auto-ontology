// SPDX-License-Identifier: Apache-2.0

import { connection } from 'next/server';
import { cache } from 'react';
import { getPrisma } from '@/lib/prisma';

const defaults = {
	name: 'DeepParser',
	primary: '#007AFF',
	secondary: '#6C33F0',
	logo: '/branding/deepparser.svg',
	favicon: '/branding/deepparser.ico',
};

export const getBranding = cache(async () => {
	await connection();
	const saved = await getPrisma().branding.findUnique({
		where: { id: 1 },
		select: {
			name: true,
			primary: true,
			secondary: true,
			logoUrl: true,
			logoMime: true,
			faviconUrl: true,
			faviconMime: true,
			updatedAt: true,
		},
	});
	const version = saved?.updatedAt.getTime();
	return {
		name: saved?.name ?? defaults.name,
		primary: saved?.primary ?? defaults.primary,
		secondary: saved?.secondary ?? defaults.secondary,
		logo: saved?.logoMime
			? `/api/branding/logo?v=${version}`
			: (saved?.logoUrl ?? defaults.logo),
		favicon: saved?.faviconMime
			? `/api/branding/favicon?v=${version}`
			: (saved?.faviconUrl ?? defaults.favicon),
		logoUrl: saved?.logoUrl ?? '',
		faviconUrl: saved?.faviconUrl ?? '',
		logoMode: saved?.logoMime ? 'upload' : saved?.logoUrl ? 'url' : 'default',
		faviconMode: saved?.faviconMime ? 'upload' : saved?.faviconUrl ? 'url' : 'default',
	} as const;
});

export type Branding = Awaited<ReturnType<typeof getBranding>>;
