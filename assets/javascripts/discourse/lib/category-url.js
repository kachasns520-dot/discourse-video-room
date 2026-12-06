import Category from "discourse/models/category";

/**
 * 分类列表的 JSON 地址。直接请求 /c/<id>.json 会先 301 到 /c/<slug>/<id>.json，
 * 远端网络下白白多一个往返；分类已在 site 数据里，直接拼出最终地址。
 */
export default function categoryListUrl(id) {
  const category = Category.findById(Number(id));
  if (!category) {
    return `/c/${id}.json`;
  }
  return `/c/${Category.slugFor(category)}/${category.id}.json`;
}
