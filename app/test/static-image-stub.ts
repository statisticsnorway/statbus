/**
 * What a static image import (`import logo from "...png"`) gives a component under jest: the shape
 * Next.js gives it (StaticImageData), so components that show images render in tests without a
 * bundler. Mapped in jest.config.ts moduleNameMapper.
 */
const image = { src: "/test-image.png", height: 64, width: 64 };
export default image;
