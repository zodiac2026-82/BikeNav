#include "BikeNavValhalla.h"

#include <boost/property_tree/json_parser.hpp>
#include <osmium/io/pbf_input.hpp>
#include <osmium/io/pbf_output.hpp>
#include <osmium/io/reader.hpp>
#include <osmium/io/writer.hpp>
#include <osmium/thread/pool.hpp>
#include <valhalla/mjolnir/util.h>
#include <valhalla/tyr/actor.h>

#include <algorithm>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <stdexcept>
#include <unordered_set>

namespace {
using IDSet = std::unordered_set<osmium::object_id_type>;

void crop_extract(const char *source, const std::string &output,
                  double south, double west, double north, double east) {
  osmium::thread::Pool pool{2};
  IDSet inside, ways, nodes;
  {
    osmium::io::Reader reader{
        source, osmium::osm_entity_bits::node | osmium::osm_entity_bits::way, pool};
    while (auto buffer = reader.read()) {
      for (const auto &object : buffer.select<osmium::OSMObject>()) {
        if (object.type() == osmium::item_type::node) {
          const auto &node = static_cast<const osmium::Node &>(object);
          const auto location = node.location();
          if (location.valid() && location.lat() >= south && location.lat() <= north &&
              location.lon() >= west && location.lon() <= east) {
            inside.insert(node.id());
          }
        } else if (object.type() == osmium::item_type::way) {
          const auto &way = static_cast<const osmium::Way &>(object);
          const auto &tags = way.tags();
          if (!tags.has_key("highway") && !tags.has_tag("route", "ferry") &&
              !tags.has_tag("railway", "platform")) {
            continue;
          }
          if (std::any_of(way.nodes().begin(), way.nodes().end(),
                          [&](const auto &node) { return inside.count(node.ref()) != 0; })) {
            ways.insert(way.id());
            for (const auto &node : way.nodes()) {
              nodes.insert(node.ref());
            }
          }
        }
      }
    }
    reader.close();
  }
  if (ways.empty()) {
    throw std::runtime_error("The Geofabrik extract has no mapped roads in this area.");
  }

  // A second streaming pass preserves the original OSM ordering and complete ways.
  osmium::io::Reader reader{source, pool};
  osmium::io::Writer writer{output, osmium::io::overwrite::allow, pool};
  while (auto buffer = reader.read()) {
    for (const auto &object : buffer.select<osmium::OSMObject>()) {
      switch (object.type()) {
      case osmium::item_type::node:
        if (nodes.count(object.id()) != 0) writer(object);
        break;
      case osmium::item_type::way:
        if (ways.count(object.id()) != 0) writer(object);
        break;
      case osmium::item_type::relation: {
        const auto &relation = static_cast<const osmium::Relation &>(object);
        if (std::any_of(relation.members().begin(), relation.members().end(),
                        [&](const auto &member) {
                          return member.type() == osmium::item_type::way &&
                                 ways.count(member.ref()) != 0;
                        })) {
          writer(relation);
        }
        break;
      }
      default:
        break;
      }
    }
  }
  writer.close();
  reader.close();
}

boost::property_tree::ptree configuration(const char *path, const char *directory) {
  boost::property_tree::ptree config;
  boost::property_tree::read_json(path, config);
  config.put("mjolnir.tile_dir", directory);
  config.put("mjolnir.concurrency", 2);
  config.put("mjolnir.max_cache_size", 64 * 1024 * 1024);
  config.put("mjolnir.data_processing.use_admin_db", false);
  for (const auto *key : {"tile_extract", "tile_url", "traffic_extract", "admin", "timezone"}) {
    config.get_child("mjolnir").erase(key);
  }
  return config;
}
} // namespace

int bikenav_build_graph(const char *config_path, const char *source_path,
                        const char *directory, double south, double west,
                        double north, double east, BikeNavGraphStage stage,
                        void *context, char **error) {
  try {
    const auto graph = std::filesystem::path(directory);
    std::filesystem::create_directories(graph);
    const auto local_extract = (graph / "corridor.osm.pbf").string();
    if (stage) stage("crop.start", 0, context);
    crop_extract(source_path, local_extract, south, west, north, east);
    if (stage) stage("crop.end", static_cast<long long>(std::filesystem::file_size(local_extract)), context);
    if (stage) stage("valhalla.build.start", 0, context);
    auto config = configuration(config_path, directory);
    if (!valhalla::mjolnir::build_tile_set(config, {local_extract})) {
      throw std::runtime_error("Valhalla could not build the local cycling graph.");
    }
    if (stage) stage("valhalla.build.end", 0, context);
    std::filesystem::remove(local_extract);
    return 1;
  } catch (const std::exception &failure) {
    *error = ::strdup(failure.what());
  } catch (...) {
    *error = ::strdup("The native graph builder stopped unexpectedly.");
  }
  return 0;
}

namespace {
char *query_graph(const char *config_path, const char *directory, const char *request,
                  bool trace, char **error) {
  try {
    valhalla::tyr::actor_t actor{configuration(config_path, directory), true};
    auto result = trace ? actor.trace_attributes(request) : actor.route(request);
    return ::strdup(result.c_str());
  } catch (const std::exception &failure) {
    *error = ::strdup(failure.what());
  } catch (...) {
    *error = ::strdup("The native router stopped unexpectedly.");
  }
  return nullptr;
}
} // namespace

char *bikenav_route_graph(const char *config_path, const char *directory,
                         const char *request, char **error) {
  return query_graph(config_path, directory, request, false, error);
}

char *bikenav_trace_graph(const char *config_path, const char *directory,
                          const char *request, char **error) {
  return query_graph(config_path, directory, request, true, error);
}

void bikenav_free_graph_string(char *string) {
  std::free(string);
}
