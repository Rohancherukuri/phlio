"""Writes avatar parts as GLB: named rig nodes (translation = pivot), each
holding one mesh with a primitive per material slot. Materials carry only a
name and a neutral colour; the app recolours them by name."""
from __future__ import annotations

import struct
import numpy as np
import pygltflib as G

# Preview colours per slot (the app replaces these at runtime).
SLOTS = {
    'skin': ([0.93, 0.70, 0.55], 0.55, 0.0),
    'hair': ([0.30, 0.20, 0.55], 0.45, 0.0),
    'ink': ([0.04, 0.04, 0.05], 0.15, 0.0),
    'iris': ([0.25, 0.15, 0.08], 0.15, 0.0),
    'eye_white': ([0.97, 0.97, 0.98], 0.2, 0.0),
    'shine': ([1.0, 1.0, 1.0], 0.1, 0.0),
    'mouth': ([0.32, 0.07, 0.08], 0.6, 0.0),
    'teeth': ([0.96, 0.96, 0.97], 0.25, 0.0),
    'tongue': ([0.85, 0.36, 0.40], 0.5, 0.0),
    'blush': ([0.95, 0.52, 0.55], 0.6, 0.0),
    'cloth': ([0.20, 0.42, 0.85], 0.85, 0.0),
    'accent': ([0.95, 0.55, 0.20], 0.8, 0.0),
    'pants': ([0.17, 0.21, 0.33], 0.85, 0.0),
    'shoe': ([0.95, 0.95, 0.95], 0.6, 0.0),
    'sole': ([0.98, 0.97, 0.95], 0.7, 0.0),
    'metal': ([0.95, 0.76, 0.35], 0.28, 1.0),
    'frame': ([0.10, 0.10, 0.12], 0.35, 0.0),
    'lens': ([0.55, 0.75, 0.95], 0.05, 0.0),
}


# The chibi look: everything on the head is modelled at body scale, then
# grown from the neck (vertices and child pivots).
HEAD_SCALE = 1.12


class Part:
    """Collects rig nodes: name -> (pivot, parent, [(slot, mesh, normals)])."""

    def __init__(self):
        self.nodes: dict[str, dict] = {}

    def add(self, rig, slot, mesh_and_normals, pivot, parent=None):
        node = self.nodes.setdefault(rig, {'pivot': np.asarray(pivot, float), 'parent': parent, 'prims': []})
        m, n = mesh_and_normals
        node['prims'].append((slot, m, n))

    def _in_head(self, name):
        while name:
            if name == 'rig:head':
                return True
            name = self.nodes[name]['parent']
        return False

    def save(self, path):
        gltf = G.GLTF2(scene=0, scenes=[G.Scene(nodes=[])], nodes=[], meshes=[], materials=[],
                       accessors=[], bufferViews=[], buffers=[])
        blob = bytearray()
        mats = {}

        def material(slot):
            if slot not in mats:
                col, rough, metal = SLOTS[slot]
                pbr = G.PbrMetallicRoughness(baseColorFactor=[*col, 0.45 if slot == 'lens' else 1.0],
                                             metallicFactor=metal, roughnessFactor=rough)
                gltf.materials.append(G.Material(name=slot, pbrMetallicRoughness=pbr,
                                                 alphaMode='BLEND' if slot == 'lens' else 'OPAQUE'))
                mats[slot] = len(gltf.materials) - 1
            return mats[slot]

        def view(data: bytes, target):
            while len(blob) % 4:
                blob.append(0)
            off = len(blob)
            blob.extend(data)
            gltf.bufferViews.append(G.BufferView(buffer=0, byteOffset=off, byteLength=len(data), target=target))
            return len(gltf.bufferViews) - 1

        def accessor(arr, kind, target, ctype=G.FLOAT, minmax=False):
            bv = view(arr.tobytes(), target)
            acc = G.Accessor(bufferView=bv, componentType=ctype, count=len(arr), type=kind)
            if minmax:
                acc.min = arr.min(0).tolist()
                acc.max = arr.max(0).tolist()
            gltf.accessors.append(acc)
            return len(gltf.accessors) - 1

        index = {}
        for name in self.nodes:
            index[name] = len(index)
        for name, node in self.nodes.items():
            prims = []
            for slot, m, normals in node['prims']:
                # Vertices are stored relative to the node's own pivot.
                v = (np.asarray(m.vertices) - node['pivot']).astype(np.float32)
                if self._in_head(name):
                    v = v * HEAD_SCALE
                nrm = np.asarray(normals, np.float32)
                f = np.asarray(m.faces, np.uint32).ravel()
                ctype = G.UNSIGNED_SHORT if len(v) < 65535 else G.UNSIGNED_INT
                f = f.astype(np.uint16 if ctype == G.UNSIGNED_SHORT else np.uint32)
                attrs = G.Attributes(POSITION=accessor(v, G.VEC3, G.ARRAY_BUFFER, minmax=True),
                                     NORMAL=accessor(nrm, G.VEC3, G.ARRAY_BUFFER))
                prims.append(G.Primitive(attributes=attrs, indices=accessor(f, G.SCALAR, G.ELEMENT_ARRAY_BUFFER, ctype),
                                         material=material(slot)))
            gltf.meshes.append(G.Mesh(name=name, primitives=prims) if prims else None)
        mesh_index = {}
        k = 0
        for name, node in self.nodes.items():
            if node['prims']:
                mesh_index[name] = k
            k += 1
        gltf.meshes = [m for m in gltf.meshes if m is not None]
        mi = 0
        for name, node in self.nodes.items():
            local = node['pivot'] - (self.nodes[node['parent']]['pivot'] if node['parent'] else 0)
            if node['parent'] and self._in_head(node['parent']):
                local = local * HEAD_SCALE  # children of the head scale with it
            gn = G.Node(name=name, translation=[float(x) for x in local], children=[])
            if node['prims']:
                gn.mesh = mi
                mi += 1
            gltf.nodes.append(gn)
        for name, node in self.nodes.items():
            if node['parent']:
                gltf.nodes[index[node['parent']]].children.append(index[name])
            else:
                gltf.scenes[0].nodes.append(index[name])
        gltf.buffers.append(G.Buffer(byteLength=len(blob)))
        gltf.set_binary_blob(bytes(blob))
        gltf.save_binary(path)
